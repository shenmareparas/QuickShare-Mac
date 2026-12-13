import XCTest
import Network
import CryptoKit
@testable import QuickShareKit

final class NearbyTransferTests: XCTestCase {
	private final class TestInboundDelegate: InboundNearbyConnectionDelegate {
		var onConsent: ((TransferMetadata, InboundNearbyConnection) -> Void)?
		var onTerminated: ((Error?) -> Void)?
		var onFileReceived: ((URL) -> Void)?
		var onProgress: ((TransferProgress) -> Void)?

		func obtainUserConsent(for transfer: TransferMetadata, from device: RemoteDeviceInfo, connection: InboundNearbyConnection) {
			onConsent?(transfer, connection)
		}

		func connectionWasTerminated(connection: InboundNearbyConnection, error: Error?) {
			onTerminated?(error)
		}

		func connection(_ connection: InboundNearbyConnection, didReceiveText text: String, isURL: Bool) {}

		func connection(_ connection: InboundNearbyConnection, didReceiveFilesAt url: URL) {
			onFileReceived?(url)
		}

		func connection(_ connection: InboundNearbyConnection, didProgressWith progress: TransferProgress) {
			onProgress?(progress)
		}
	}

	private final class TestOutboundDelegate: OutboundNearbyConnectionDelegate {
		var onEstablished: (() -> Void)?
		var onAccepted: (() -> Void)?
		var onProgress: ((TransferProgress) -> Void)?
		var onFailed: ((Error) -> Void)?
		var onFinished: (() -> Void)?

		func outboundConnectionWasEstablished(connection: OutboundNearbyConnection) {
			onEstablished?()
		}

		func outboundConnection(connection: OutboundNearbyConnection, progress: TransferProgress) {
			onProgress?(progress)
		}

		func outboundConnectionTransferAccepted(connection: OutboundNearbyConnection) {
			onAccepted?()
		}

		func outboundConnection(connection: OutboundNearbyConnection, failedWithError: Error) {
			onFailed?(failedWithError)
		}

		func outboundConnectionTransferFinished(connection: OutboundNearbyConnection) {
			onFinished?()
		}
	}

	private func makeTempDir() throws -> URL {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShareTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		return dir
	}

	private func makeDeterministicData(byteCount: Int, seed: UInt8) -> Data {
		var data = Data(count: byteCount)
		data.withUnsafeMutableBytes { buf in
			guard let ptr = buf.bindMemory(to: UInt8.self).baseAddress else { return }
			for i in 0..<byteCount {
				ptr[i] = seed &+ UInt8(truncatingIfNeeded: i &* 31 &+ (i >> 8))
			}
		}
		return data
	}

	private func runLoopbackTransfer(fileSizes: [Int]) throws -> (receivedURLs: [URL], sourceURLs: [URL], progressEvents: [TransferProgress], inboundProgressEvents: [TransferProgress], elapsedSeconds: CFAbsoluteTime, cleanupDir: URL) {
		let tempDir = try makeTempDir()
		let srcDir = tempDir.appendingPathComponent("src", isDirectory: true)
		let dstDir = tempDir.appendingPathComponent("dst", isDirectory: true)
		try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

		var sourceURLs: [URL] = []
		for (index, size) in fileSizes.enumerated() {
			let url = srcDir.appendingPathComponent("file_\(index).bin")
			let data = makeDeterministicData(byteCount: size, seed: UInt8(truncatingIfNeeded: index + 1))
			try data.write(to: url)
			sourceURLs.append(url)
		}

		let listenerReady = expectation(description: "listener ready")
		let inboundDone = expectation(description: "inbound finished")
		let outboundDone = expectation(description: "outbound finished")

		let tcp = NWProtocolTCP.Options()
		tcp.noDelay = true
		let params = NWParameters(tls: .none, tcp: tcp)
		params.serviceClass = .responsiveData
		let listener = try NWListener(using: params, on: .any)

		let inboundDelegate = TestInboundDelegate()
		let outboundDelegate = TestOutboundDelegate()
		var inboundConn: InboundNearbyConnection?
		var receivedURLs: [URL] = []
		var outboundProgress: [TransferProgress] = []
		var inboundProgress: [TransferProgress] = []
		var inboundError: Error?
		var outboundError: Error?
		let stateLock = NSLock()
		var transferStartTime: CFAbsoluteTime = 0

		inboundDelegate.onConsent = { _, conn in
			conn.submitUserConsent(accepted: true)
		}
		inboundDelegate.onFileReceived = { url in
			stateLock.lock()
			receivedURLs.append(url)
			stateLock.unlock()
		}
		inboundDelegate.onProgress = { progress in
			stateLock.lock()
			inboundProgress.append(progress)
			stateLock.unlock()
		}
		inboundDelegate.onTerminated = { err in
			inboundError = err
			inboundDone.fulfill()
		}

		outboundDelegate.onAccepted = {
			stateLock.lock()
			transferStartTime = CFAbsoluteTimeGetCurrent()
			stateLock.unlock()
		}
		outboundDelegate.onProgress = { progress in
			stateLock.lock()
			outboundProgress.append(progress)
			stateLock.unlock()
		}
		outboundDelegate.onFailed = { err in
			outboundError = err
			outboundDone.fulfill()
		}
		outboundDelegate.onFinished = {
			outboundDone.fulfill()
		}

		listener.stateUpdateHandler = { state in
			if case .ready = state {
				listenerReady.fulfill()
			}
		}
		listener.newConnectionHandler = { nwConn in
			let conn = InboundNearbyConnection(connection: nwConn, id: "inbound-test", destinationDirectory: dstDir)
			conn.delegate = inboundDelegate
			inboundConn = conn
			conn.start()
		}
		listener.start(queue: .main)
		wait(for: [listenerReady], timeout: 5.0)

		guard let port = listener.port else {
			XCTFail("Listener missing port")
			throw NearbyError.inputOutput
		}

		let clientNW = NWConnection(host: .ipv4(.loopback), port: port, using: params)
		let outboundConn = OutboundNearbyConnection(connection: clientNW, id: "outbound-test", urlsToSend: sourceURLs)
		outboundConn.delegate = outboundDelegate
		outboundConn.start()

		wait(for: [outboundDone, inboundDone], timeout: 30.0)
		let elapsed = CFAbsoluteTimeGetCurrent() - transferStartTime

		listener.cancel()
		_ = inboundConn

		XCTAssertNil(inboundError)
		XCTAssertNil(outboundError)
		return (receivedURLs, sourceURLs, outboundProgress, inboundProgress, elapsed, tempDir)
	}

	func testMultiFileLoopbackTransferIntegrity() throws {
		// Exercises 0-byte file, sub-chunk file, and multi-chunk file across the 4-chunk pipeline
		let sizes = [0, 1537, 6 * 1024 * 1024 + 12345]
		let result = try runLoopbackTransfer(fileSizes: sizes)
		defer { try? FileManager.default.removeItem(at: result.cleanupDir) }

		XCTAssertEqual(result.receivedURLs.count, sizes.count)
		for (src, dst) in zip(result.sourceURLs, result.receivedURLs) {
			let expected = try Data(contentsOf: src)
			let actual = try Data(contentsOf: dst)
			XCTAssertEqual(actual.count, expected.count)
			XCTAssertEqual(SHA256.hash(data: actual), SHA256.hash(data: expected))
		}

		let lastProgress = try XCTUnwrap(result.progressEvents.last)
		let totalExpected = Int64(sizes.reduce(0, +))
		XCTAssertEqual(lastProgress.transferredBytes, totalExpected)
		XCTAssertEqual(lastProgress.totalBytes, totalExpected)

		let firstInbound = try XCTUnwrap(result.inboundProgressEvents.first)
		XCTAssertEqual(firstInbound.transferredBytes, 0)
		XCTAssertNotNil(firstInbound.currentFileName)
		let lastInbound = try XCTUnwrap(result.inboundProgressEvents.last)
		XCTAssertEqual(lastInbound.transferredBytes, totalExpected)
		XCTAssertEqual(lastInbound.totalBytes, totalExpected)
		var prevBytes: Int64 = 0
		for event in result.inboundProgressEvents {
			XCTAssertGreaterThanOrEqual(event.transferredBytes, prevBytes)
			prevBytes = event.transferredBytes
		}
	}

	func testLoopbackLargeTransferThroughputAndThrottling() throws {
		let size = 64 * 1024 * 1024
		let result = try runLoopbackTransfer(fileSizes: [size])
		defer { try? FileManager.default.removeItem(at: result.cleanupDir) }

		XCTAssertEqual(result.receivedURLs.count, 1)
		guard result.receivedURLs.count == 1 else { return }
		let srcHash = SHA256.hash(data: try Data(contentsOf: result.sourceURLs[0]))
		let dstHash = SHA256.hash(data: try Data(contentsOf: result.receivedURLs[0]))
		XCTAssertEqual(srcHash, dstHash)

		let mbps = (Double(size) * 8.0) / max(result.elapsedSeconds, 0.001) / 1_000_000.0
		print(String(format: "Loopback 64 MiB transfer: %.3f s (%.1f Mbps)", result.elapsedSeconds, mbps))
		XCTAssertLessThan(result.progressEvents.count, 64, "Progress callbacks should be throttled rather than firing on every chunk")
		XCTAssertEqual(result.progressEvents.last?.transferredBytes, Int64(size))
		XCTAssertEqual(result.inboundProgressEvents.first?.transferredBytes, 0)
		XCTAssertEqual(result.inboundProgressEvents.last?.transferredBytes, Int64(size))
	}

	func testOversizedFrameRejectedCleanly() throws {
		let listenerReady = expectation(description: "listener ready")
		let inboundClosed = expectation(description: "inbound rejected oversized frame")

		let listener = try NWListener(using: .tcp, on: .any)
		let inboundDelegate = TestInboundDelegate()
		var capturedError: Error?

		inboundDelegate.onTerminated = { err in
			capturedError = err
			inboundClosed.fulfill()
		}

		var inboundConn: InboundNearbyConnection?
		listener.stateUpdateHandler = { state in
			if case .ready = state { listenerReady.fulfill() }
		}
		listener.newConnectionHandler = { nwConn in
			let conn = InboundNearbyConnection(connection: nwConn, id: "oversize-test", destinationDirectory: nil)
			conn.delegate = inboundDelegate
			inboundConn = conn
			conn.start()
		}
		listener.start(queue: .main)
		wait(for: [listenerReady], timeout: 5.0)

		let client = NWConnection(host: .ipv4(.loopback), port: listener.port!, using: .tcp)
		let clientReady = expectation(description: "client connected")
		client.stateUpdateHandler = { state in
			if case .ready = state {
				clientReady.fulfill()
			}
		}
		client.start(queue: .main)
		wait(for: [clientReady], timeout: 5.0)

		// Send a 4-byte length prefix equal to SANE_FRAME_LENGTH (5 MiB)
		let badLen = UInt32(NearbyConnection.SANE_FRAME_LENGTH)
		let header = Data([
			UInt8((badLen >> 24) & 0xFF),
			UInt8((badLen >> 16) & 0xFF),
			UInt8((badLen >> 8) & 0xFF),
			UInt8(badLen & 0xFF)
		])
		client.send(content: header, completion: .contentProcessed({ _ in }))

		wait(for: [inboundClosed], timeout: 5.0)
		client.cancel()
		listener.cancel()
		_ = inboundConn

		XCTAssertNotNil(capturedError)
	}

	func testOutboundConnectionFailureNotifiesDelegateOnClosure() throws {
		// Accept and immediately close the TCP connection on the server side, and verify
		// OutboundNearbyConnection invokes failedWithError exactly once on closure.
		let listener = try NWListener(using: .tcp, on: .any)
		let ready = expectation(description: "listener ready")
		listener.stateUpdateHandler = { state in
			if case .ready = state { ready.fulfill() }
		}
		listener.newConnectionHandler = { conn in
			conn.stateUpdateHandler = { state in
				if case .ready = state {
					conn.cancel()
				}
			}
			conn.start(queue: .main)
		}
		listener.start(queue: .main)
		wait(for: [ready], timeout: 5.0)
		let port = try XCTUnwrap(listener.port)

		let failedExp = expectation(description: "outbound failed notified")
		var failCount = 0
		let delegate = TestOutboundDelegate()
		delegate.onFailed = { _ in
			failCount += 1
			if failCount == 1 {
				failedExp.fulfill()
			}
		}

		let nwConn = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
		let outbound = OutboundNearbyConnection(connection: nwConn, id: "fail-test", content: .text("hello", isURL: false))
		outbound.delegate = delegate
		outbound.start()

		wait(for: [failedExp], timeout: 5.0)
		listener.cancel()
		// Give any duplicate callbacks a chance to surface.
		RunLoop.current.run(until: Date().addingTimeInterval(0.1))
		XCTAssertEqual(failCount, 1)
	}
}
