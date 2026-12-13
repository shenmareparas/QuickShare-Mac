//
//  OutboundNearbyConnection.swift
//  QuickShareKit
//
//  Created by Grishka on 23.09.2023.
//  Extended for QuickShare: the sender can now push plain text (e.g. the
//  clipboard) in addition to files and links.
//

import Foundation
import Network
import CryptoKit
import CommonCrypto
import System
import UniformTypeIdentifiers

import SwiftECC
import BigInt

/// What we want to push to the remote device.
enum OutgoingContent{
	/// One or more files on disk.
	case files([URL])
	/// A single string. `isURL` controls whether it is advertised to the peer as
	/// a clickable link or as a plain text snippet.
	case text(String, isURL:Bool)
}

class OutboundNearbyConnection:NearbyConnection{
	private static let chunkSize=512*1024
	private static let maxInFlightChunks=8
	private static let progressUpdateInterval:CFAbsoluteTime=0.05

	private var currentState:State = .initial
	private let content:OutgoingContent
	private var ukeyClientFinishMsgData:Data?
	private var queue:[OutgoingFileTransfer]=[]
	private var currentTransfer:OutgoingFileTransfer?
	public var delegate:OutboundNearbyConnectionDelegate?
	private var totalBytesToSend:Int64=0
	private var totalBytesSent:Int64=0
	/// Files this transfer will move, and how many have already finished, so
	/// the UI can say "3 of 7" and list each one.
	private var totalFiles=0
	private var filesCompleted=0
	/// Every file in this transfer, in send order, kept for the whole transfer
	/// so finished files can still be listed after they leave `queue`.
	private var filePlan:[Sharing_Nearby_FileMetadata]=[]
	private var cancelled:Bool=false
	private var textPayloadID:Int64=0
	private var inFlightChunks:Int=0
	private var finishedEnqueueingFiles:Bool=false
	private var transferFinished:Bool=false
	private var didNotifyCompletion:Bool=false
	private var lastProgressNotificationTime:CFAbsoluteTime=0
	
	public var qrCodePrivateKey:ECPrivateKey?
	
	enum State{
		case initial, sentUkeyClientInit, sentUkeyClientFinish, sentPairedKeyEncryption, sentPairedKeyResult, sentIntroduction, sendingFiles
	}
	
	init(connection:NWConnection, id:String, content:OutgoingContent){
		self.content=content
		super.init(connection: connection, id: id)
		if case .text = content{
			textPayloadID=Int64.random(in: Int64.min...Int64.max)
		}
	}
	
	/// Backwards-compatible convenience used by the share extension: a single
	/// non-file URL is sent as a link, everything else as files.
	convenience init(connection:NWConnection, id:String, urlsToSend:[URL]){
		if urlsToSend.count==1 && !urlsToSend[0].isFileURL{
			self.init(connection: connection, id: id, content: .text(urlsToSend[0].absoluteString, isURL: true))
		}else{
			self.init(connection: connection, id: id, content: .files(urlsToSend))
		}
	}
	
	deinit {
		if let transfer=currentTransfer, let handle=transfer.handle{
			try? handle.close()
		}
		for transfer in queue{
			if let handle=transfer.handle{
				try? handle.close()
			}
		}
	}
	
	public func cancel(){
		NearbyConnection.dispatchQueue.async {
			guard !self.cancelled && !self.connectionClosed else { return }
			self.cancelled=true
			self.lastError=NearbyError.canceled(reason: .userCanceled)
			if self.encryptionDone{
				var cancel=Sharing_Nearby_Frame()
				cancel.version = .v1
				cancel.v1=Sharing_Nearby_V1Frame()
				cancel.v1.type = .cancel
				try? self.sendTransferSetupFrame(cancel)
			}
			try? self.sendDisconnectionAndDisconnect()
		}
	}

	override func handleConnectionClosure() {
		super.handleConnectionClosure()
		if !didNotifyCompletion {
			didNotifyCompletion=true
			delegate?.outboundConnection(connection: self, failedWithError: lastError ?? NearbyError.protocolError("Connection closed"))
		}
	}
	
	override func connectionReady() {
		super.connectionReady()
		do{
			try sendConnectionRequest()
			try sendUkey2ClientInit()
		}catch{
			lastError=error
			protocolError()
		}
	}
	
	override func isServer() -> Bool {
		return false
	}
	
	override func processReceivedFrame(frameData: Data) {
		do{
			#if DEBUG
			print("received \(frameData), state is \(currentState)")
			#endif
			switch currentState {
			case .initial:
				protocolError()
			case .sentUkeyClientInit:
				try processUkey2ServerInit(frame: try Securegcm_Ukey2Message(serializedData: frameData), raw: frameData)
			case .sentUkeyClientFinish:
				try processConnectionResponse(frame: try Location_Nearby_Connections_OfflineFrame(serializedData: frameData))
			default:
				let smsg=try Securemessage_SecureMessage(serializedData: frameData)
				try decryptAndProcessReceivedSecureMessage(smsg)
			}
		}catch{
			if case NearbyError.ukey2=error{
			}else if currentState == .sentUkeyClientInit{
				sendUkey2Alert(type: .badMessage)
			}
			lastError=error
			protocolError()
		}
	}
	
	override func processTransferSetupFrame(_ frame: Sharing_Nearby_Frame) throws {
		if frame.hasV1 && frame.v1.hasType, case .cancel = frame.v1.type {
			print("Transfer canceled")
			didNotifyCompletion=true
			try sendDisconnectionAndDisconnect()
			delegate?.outboundConnection(connection: self, failedWithError: NearbyError.canceled(reason: .userCanceled))
			return
		}
		switch currentState{
		case .sentPairedKeyEncryption:
			try processPairedKeyEncryption(frame: frame)
		case .sentPairedKeyResult:
			try processPairedKeyResult(frame: frame)
		case .sentIntroduction:
			try processConsent(frame: frame)
		case .sendingFiles:
			break
		default:
			assertionFailure("Unexpected state \(currentState)")
		}
	}
	
	override func protocolError() {
		super.protocolError()
		if !didNotifyCompletion {
			didNotifyCompletion=true
			delegate?.outboundConnection(connection: self, failedWithError: lastError ?? NearbyError.protocolError("Protocol error"))
		}
	}
	
	private func sendConnectionRequest() throws {
		var frame=Location_Nearby_Connections_OfflineFrame()
		frame.version = .v1
		frame.v1=Location_Nearby_Connections_V1Frame()
		frame.v1.type = .connectionRequest
		frame.v1.connectionRequest=Location_Nearby_Connections_ConnectionRequestFrame()
		frame.v1.connectionRequest.endpointID=String(bytes: NearbyConnectionManager.shared.endpointID, encoding: .ascii)!
		frame.v1.connectionRequest.endpointName=Host.current().localizedName!
		let endpointInfo=EndpointInfo(name: Host.current().localizedName!, deviceType: .computer)
		frame.v1.connectionRequest.endpointInfo=endpointInfo.serialize()
		frame.v1.connectionRequest.mediums=[.wifiLan]
		sendFrameAsync(try frame.serializedData())
	}
	
	private func sendUkey2ClientInit() throws {
		let domain=Domain.instance(curve: .EC256r1)
		let (pubKey, privKey)=domain.makeKeyPair()
		publicKey=pubKey
		privateKey=privKey
		
		var finishFrame=Securegcm_Ukey2Message()
		finishFrame.messageType = .clientFinish
		var finish=Securegcm_Ukey2ClientFinished()
		var pkey=Securemessage_GenericPublicKey()
		pkey.type = .ecP256
		pkey.ecP256PublicKey=Securemessage_EcP256PublicKey()
		pkey.ecP256PublicKey.x=Data(pubKey.w.x.asSignedBytes())
		pkey.ecP256PublicKey.y=Data(pubKey.w.y.asSignedBytes())
		finish.publicKey=try pkey.serializedData()
		finishFrame.messageData=try finish.serializedData()
		ukeyClientFinishMsgData=try finishFrame.serializedData()
		
		var frame=Securegcm_Ukey2Message()
		frame.messageType = .clientInit
		
		var clientInit=Securegcm_Ukey2ClientInit()
		clientInit.version=1
		clientInit.random=Data.randomData(length: 32)
		clientInit.nextProtocol="AES_256_CBC-HMAC_SHA256"
		var sha=SHA512()
		sha.update(data: ukeyClientFinishMsgData!)
		var commitment=Securegcm_Ukey2ClientInit.CipherCommitment()
		commitment.commitment=Data(sha.finalize())
		commitment.handshakeCipher = .p256Sha512
		clientInit.cipherCommitments.append(commitment)
		frame.messageData=try clientInit.serializedData()
		
		ukeyClientInitMsgData=try frame.serializedData()
		sendFrameAsync(ukeyClientInitMsgData!)
		currentState = .sentUkeyClientInit
	}
	
	private func processUkey2ServerInit(frame:Securegcm_Ukey2Message, raw:Data) throws{
		ukeyServerInitMsgData=raw
		guard frame.messageType == .serverInit else{
			sendUkey2Alert(type: .badMessageType)
			throw NearbyError.ukey2
		}
		let serverInit=try Securegcm_Ukey2ServerInit(serializedData: frame.messageData)
		guard serverInit.version==1 else{
			sendUkey2Alert(type: .badVersion)
			throw NearbyError.ukey2
		}
		guard serverInit.random.count==32 else{
			sendUkey2Alert(type: .badRandom)
			throw NearbyError.ukey2
		}
		guard serverInit.handshakeCipher == .p256Sha512 else{
			sendUkey2Alert(type: .badHandshakeCipher)
			throw NearbyError.ukey2
		}
		
		let serverKey=try Securemessage_GenericPublicKey(serializedData: serverInit.publicKey)
		try finalizeKeyExchange(peerKey: serverKey)
		sendFrameAsync(ukeyClientFinishMsgData!)
		currentState = .sentUkeyClientFinish
		
		var resp=Location_Nearby_Connections_OfflineFrame()
		resp.version = .v1
		resp.v1=Location_Nearby_Connections_V1Frame()
		resp.v1.type = .connectionResponse
		resp.v1.connectionResponse=Location_Nearby_Connections_ConnectionResponseFrame()
		resp.v1.connectionResponse.response = .accept
		resp.v1.connectionResponse.status=0
		resp.v1.connectionResponse.osInfo=Location_Nearby_Connections_OsInfo()
		resp.v1.connectionResponse.osInfo.type = .apple
		sendFrameAsync(try resp.serializedData())
		
		encryptionDone=true
		delegate?.outboundConnectionWasEstablished(connection: self)
	}
	
	private func processConnectionResponse(frame:Location_Nearby_Connections_OfflineFrame) throws{
		#if DEBUG
		print("connection response: \(frame)")
		#endif
		guard frame.version == .v1 else {throw NearbyError.protocolError("Unexpected offline frame version \(frame.version)")}
		guard frame.v1.type == .connectionResponse else {throw NearbyError.protocolError("Unexpected frame type \(frame.v1.type)")}
		guard frame.v1.connectionResponse.response == .accept else {throw NearbyError.protocolError("Connection was rejected by recipient")}
		
		var pairedEncryption=Sharing_Nearby_Frame()
		pairedEncryption.version = .v1
		pairedEncryption.v1=Sharing_Nearby_V1Frame()
		pairedEncryption.v1.type = .pairedKeyEncryption
		pairedEncryption.v1.pairedKeyEncryption=Sharing_Nearby_PairedKeyEncryptionFrame()
		pairedEncryption.v1.pairedKeyEncryption.secretIDHash=Data.randomData(length: 6)
		pairedEncryption.v1.pairedKeyEncryption.signedData=Data.randomData(length: 72)
		if let qrKey=qrCodePrivateKey{
			let signature=qrKey.sign(msg: authKey!.data())
			var serializedSignature=Data(signature.r)
			serializedSignature.append(Data(signature.s))
			pairedEncryption.v1.pairedKeyEncryption.qrCodeHandshakeData=serializedSignature
		}
		try sendTransferSetupFrame(pairedEncryption)
		
		currentState = .sentPairedKeyEncryption
	}
	
	private func processPairedKeyEncryption(frame:Sharing_Nearby_Frame) throws{
		guard frame.hasV1, frame.v1.hasPairedKeyEncryption else { throw NearbyError.requiredFieldMissing("sharingNearbyFrame.v1.pairedKeyEncryption") }
		var pairedResult=Sharing_Nearby_Frame()
		pairedResult.version = .v1
		pairedResult.v1=Sharing_Nearby_V1Frame()
		pairedResult.v1.type = .pairedKeyResult
		pairedResult.v1.pairedKeyResult=Sharing_Nearby_PairedKeyResultFrame()
		pairedResult.v1.pairedKeyResult.status = .unable
		try sendTransferSetupFrame(pairedResult)
		currentState = .sentPairedKeyResult
	}
	
	private func processPairedKeyResult(frame:Sharing_Nearby_Frame) throws{
		guard frame.hasV1, frame.v1.hasPairedKeyResult else { throw NearbyError.requiredFieldMissing("sharingNearbyFrame.v1.pairedKeyResult") }
		
		var introduction=Sharing_Nearby_Frame()
		introduction.version = .v1
		introduction.v1.type = .introduction
		switch content{
		case let .text(value, isURL):
			var meta=Sharing_Nearby_TextMetadata()
			meta.type = isURL ? .url : .text
			if isURL{
				meta.textTitle=URL(string: value)?.host ?? "URL"
			}else{
				// Android uses this as the attachment's title and rejects a text
				// attachment that has none as an unsupported type.
				meta.textTitle=OutboundNearbyConnection.textTitle(for: value)
			}
			meta.size=Int64(value.utf8.count)
			meta.payloadID=textPayloadID
			introduction.v1.introduction.textMetadata.append(meta)
		case let .files(urls):
			for url in urls{
				guard url.isFileURL else {continue}
				var meta=Sharing_Nearby_FileMetadata()
				meta.name=OutboundNearbyConnection.sanitizeFileName(name: url.lastPathComponent)
				let attrs=try FileManager.default.attributesOfItem(atPath: url.path)
				meta.size=(attrs[FileAttributeKey.size] as! NSNumber).int64Value
				let typeID=try? url.resourceValues(forKeys: [.typeIdentifierKey]).typeIdentifier
				meta.mimeType="application/octet-stream"
				if let typeID=typeID, let type=UTType(typeID), let mimeType=type.preferredMIMEType{
					meta.mimeType=mimeType
				}
				if meta.mimeType.starts(with: "image/"){
					meta.type = .image
				}else if meta.mimeType.starts(with: "video/"){
					meta.type = .video
				}else if(meta.mimeType.starts(with: "audio/")){
					meta.type = .audio
				}else if(url.pathExtension.lowercased()=="apk"){
					meta.type = .androidApp
				}else{
					meta.type = .unknown
				}
				meta.payloadID=Int64.random(in: Int64.min...Int64.max)
				let handle=try FileHandle(forReadingFrom: url)
				_ = fcntl(handle.fileDescriptor, F_RDAHEAD, 1)
				queue.append(OutgoingFileTransfer(url: url, payloadID: meta.payloadID, handle: handle, totalBytes: meta.size, currentOffset: 0))
				introduction.v1.introduction.fileMetadata.append(meta)
				filePlan.append(meta)
				totalBytesToSend+=meta.size
				totalFiles+=1
			}
		}
		#if DEBUG
		print("sent introduction: \(introduction)")
		#endif
		try sendTransferSetupFrame(introduction)
		
		currentState = .sentIntroduction
	}
	
	private func processConsent(frame:Sharing_Nearby_Frame) throws{
		guard frame.version == .v1, frame.v1.type == .response else {throw NearbyError.requiredFieldMissing("sharingNearbyFrame.v1.type==response")}
		switch frame.v1.connectionResponse.status{
		case .accept:
			currentState = .sendingFiles
			delegate?.outboundConnectionTransferAccepted(connection: self)
			if case .text = content{
				try sendText()
			}else{
				try pumpFileQueue()
			}
		case .reject, .unknown:
			didNotifyCompletion=true
			delegate?.outboundConnection(connection: self, failedWithError: NearbyError.canceled(reason: .userRejected))
			try sendDisconnectionAndDisconnect()
		case .notEnoughSpace:
			didNotifyCompletion=true
			delegate?.outboundConnection(connection: self, failedWithError: NearbyError.canceled(reason: .notEnoughSpace))
			try sendDisconnectionAndDisconnect()
		case .timedOut:
			didNotifyCompletion=true
			delegate?.outboundConnection(connection: self, failedWithError: NearbyError.canceled(reason: .timedOut))
			try sendDisconnectionAndDisconnect()
		case .unsupportedAttachmentType:
			didNotifyCompletion=true
			delegate?.outboundConnection(connection: self, failedWithError: NearbyError.canceled(reason: .unsupportedType))
			try sendDisconnectionAndDisconnect()
		}
	}
	
	private func sendText() throws{
		guard case let .text(value, _) = content else { return }
		try sendBytesPayload(data: Data(value.utf8), id: textPayloadID)
		didNotifyCompletion=true
		delegate?.outboundConnectionTransferFinished(connection: self)
		try sendDisconnectionAndDisconnect()
	}
	
	/// Per-file progress for the UI. Files go out one at a time in the order
	/// they were queued, so anything before `filesCompleted` is done, that file
	/// is the one being read, and the rest have not started.
	private func fileProgress()->[TransferProgress.FileProgress]{
		filePlan.enumerated().map{ index, meta in
			let transferred:Int64
			if index<filesCompleted{
				transferred=meta.size
			}else if index==filesCompleted, let current=currentTransfer{
				transferred=current.currentOffset
			}else{
				transferred=0
			}
			return TransferProgress.FileProgress(name: meta.name, transferredBytes: transferred, totalBytes: meta.size)
		}
	}
	
	private func advanceToNextFileIfNeeded() throws -> Bool{
		while currentTransfer==nil || currentTransfer!.currentOffset>=currentTransfer!.totalBytes{
			if let finished=currentTransfer{
				try finished.handle?.close()
				filesCompleted+=1
				currentTransfer=nil
			}
			if queue.isEmpty{
				finishedEnqueueingFiles=true
				return false
			}
			currentTransfer=queue.removeFirst()
			if currentTransfer!.totalBytes==0{
				try sendEOF(for: currentTransfer!)
			}
		}
		return true
	}

	private func sendEOF(for transfer:OutgoingFileTransfer) throws{
		var eofTransfer=Location_Nearby_Connections_PayloadTransferFrame()
		eofTransfer.packetType = .data
		eofTransfer.payloadChunk.offset=transfer.currentOffset
		eofTransfer.payloadChunk.flags=1 // .lastChunk
		eofTransfer.payloadHeader.id=transfer.payloadID
		eofTransfer.payloadHeader.type = .file
		eofTransfer.payloadHeader.totalSize=transfer.totalBytes
		eofTransfer.payloadHeader.isSensitive=false

		var wrapper=Location_Nearby_Connections_OfflineFrame()
		wrapper.version = .v1
		wrapper.v1=Location_Nearby_Connections_V1Frame()
		wrapper.v1.type = .payloadTransfer
		wrapper.v1.payloadTransfer=eofTransfer
		inFlightChunks+=1
		try encryptAndSendOfflineFrame(wrapper, completion: {
			self.onFrameSent()
		})
		#if DEBUG
		print("sent EOF, current transfer: \(transfer)")
		#endif
	}

	private func onFrameSent(){
		if cancelled || connectionClosed || transferFinished{
			return
		}
		inFlightChunks=max(0, inFlightChunks-1)
		do{
			try pumpFileQueue()
		}catch{
			lastError=error
			protocolError()
		}
	}

	private func notifyProgressIfNeeded(force:Bool){
		let now=CFAbsoluteTimeGetCurrent()
		if !force && (now-lastProgressNotificationTime)<Self.progressUpdateInterval{
			return
		}
		lastProgressNotificationTime=now
		delegate?.outboundConnection(connection: self, progress: TransferProgress(
			transferredBytes: totalBytesSent,
			totalBytes: totalBytesToSend,
			currentFileName: currentTransfer?.url.lastPathComponent,
			filesTransferred: filesCompleted,
			filesTotal: totalFiles,
			files: fileProgress()))
	}

	private func pumpFileQueue() throws{
		if cancelled || connectionClosed || transferFinished{
			return
		}
		var batchError:Error?
		connection.batch {
			do{
				while inFlightChunks<Self.maxInFlightChunks && !cancelled && !connectionClosed && !finishedEnqueueingFiles{
					guard try advanceToNextFileIfNeeded() else { break }
					guard let transfer=currentTransfer, let handle=transfer.handle else { break }
					guard let fileBuffer=try handle.read(upToCount: Self.chunkSize), !fileBuffer.isEmpty else{
						throw NearbyError.inputOutput
					}

					var payloadFrame=Location_Nearby_Connections_PayloadTransferFrame()
					payloadFrame.packetType = .data
					payloadFrame.payloadChunk.offset=transfer.currentOffset
					payloadFrame.payloadChunk.flags=0
					payloadFrame.payloadChunk.body=fileBuffer
					payloadFrame.payloadHeader.id=transfer.payloadID
					payloadFrame.payloadHeader.type = .file
					payloadFrame.payloadHeader.totalSize=transfer.totalBytes
					payloadFrame.payloadHeader.isSensitive=false

					let newOffset=transfer.currentOffset+Int64(fileBuffer.count)
					currentTransfer!.currentOffset=newOffset
					totalBytesSent+=Int64(fileBuffer.count)

					var wrapper=Location_Nearby_Connections_OfflineFrame()
					wrapper.version = .v1
					wrapper.v1=Location_Nearby_Connections_V1Frame()
					wrapper.v1.type = .payloadTransfer
					wrapper.v1.payloadTransfer=payloadFrame

					inFlightChunks+=1
					try encryptAndSendOfflineFrame(wrapper, completion: {
						self.onFrameSent()
					})

					if newOffset==transfer.totalBytes{
						try sendEOF(for: currentTransfer!)
					}

					notifyProgressIfNeeded(force: totalBytesSent==totalBytesToSend)
				}
				// Handle trailing 0-byte file or empty queue once all chunks are enqueued
				if !finishedEnqueueingFiles{
					_ = try advanceToNextFileIfNeeded()
				}
			}catch{
				batchError=error
			}
		}
		if let error=batchError{
			throw error
		}
		if finishedEnqueueingFiles && inFlightChunks==0 && !cancelled && !transferFinished{
			transferFinished=true
			didNotifyCompletion=true
			#if DEBUG
			print("Disconnecting because all files have been transferred")
			#endif
			try sendDisconnectionAndDisconnect()
			delegate?.outboundConnectionTransferFinished(connection: self)
		}
	}
	
	private static func sanitizeFileName(name:String)->String{
		return name.replacingOccurrences(of: "[\\/\\\\?%\\*:\\|\"<>=]", with: "_", options: .regularExpression)
	}
	
	/// A short, single-line title for a plain text share. Android shows it in the
	/// receiving UI and refuses text attachments that have an empty title.
	private static func textTitle(for text:String)->String{
		let firstLine=text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
		let trimmed=firstLine.trimmingCharacters(in: .whitespaces)
		if trimmed.isEmpty{
			return "Text"
		}
		return trimmed.count>100 ? String(trimmed.prefix(100))+"…" : trimmed
	}
}

fileprivate struct OutgoingFileTransfer{
	let url:URL
	let payloadID:Int64
	let handle:FileHandle?
	let totalBytes:Int64
	var currentOffset:Int64
}

protocol OutboundNearbyConnectionDelegate:AnyObject{
	func outboundConnectionWasEstablished(connection:OutboundNearbyConnection)
	func outboundConnection(connection:OutboundNearbyConnection, progress:TransferProgress)
	func outboundConnectionTransferAccepted(connection:OutboundNearbyConnection)
	func outboundConnection(connection:OutboundNearbyConnection, failedWithError:Error)
	func outboundConnectionTransferFinished(connection:OutboundNearbyConnection)
}
