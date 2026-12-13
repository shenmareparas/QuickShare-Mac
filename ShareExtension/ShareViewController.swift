//
//  ShareViewController.swift
//  ShareExtension
//
//  Created by Grishka on 12.09.2023.
//  Overhauled for macOS 27 Liquid Glass SwiftUI UI.
//

import Foundation
import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import QuickShareKit
import QRCode

class ShareViewController: NSViewController, ShareExtensionDelegate {

	private var urls: [URL] = []
	private var chosenDevice: RemoteDeviceInfo?
	private let viewModel = ShareExtensionViewModel()
	private var hostingController: NSHostingController<ShareExtensionView>?

	override func loadView() {
		let contentSize = NSSize(width: 400, height: 340)
		let hosting = NSHostingController(rootView: ShareExtensionView(viewModel: viewModel))
		hosting.view.frame = NSRect(origin: .zero, size: contentSize)
		hostingController = hosting
		self.view = hosting.view
		self.preferredContentSize = contentSize
		self.addChild(hosting)

		wireViewModel()
		launchHostAppIfNeeded()
		loadAttachments()
	}

	private func launchHostAppIfNeeded() {
		let hostBundleID = "app.quickshare.mac"
		guard NSRunningApplication.runningApplications(withBundleIdentifier: hostBundleID).isEmpty else {
			return
		}
		// ShareExtension.appex lives at QuickShare.app/Contents/PlugIns/ShareExtension.appex
		let hostAppURL = Bundle.main.bundleURL
			.deletingLastPathComponent()
			.deletingLastPathComponent()
			.deletingLastPathComponent()
		guard hostAppURL.pathExtension == "app" else { return }

		let config = NSWorkspace.OpenConfiguration()
		config.activates = false
		NSWorkspace.shared.openApplication(at: hostAppURL, configuration: config, completionHandler: nil)
	}

	private func wireViewModel() {
		viewModel.onSelectDevice = { [weak self] device in
			self?.startTransfer(to: device)
		}
		viewModel.onCancel = { [weak self] in
			guard let self = self else { return }
			NearbyConnectionManager.shared.removeShareExtensionDelegate(self)
			NearbyConnectionManager.shared.clearQrCodeKey()
			NearbyConnectionManager.shared.stopDeviceDiscovery()
			let cancelError = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)
			self.extensionContext?.cancelRequest(withError: cancelError)
		}
		viewModel.onDone = { [weak self] in
			guard let self = self else { return }
			NearbyConnectionManager.shared.removeShareExtensionDelegate(self)
			NearbyConnectionManager.shared.clearQrCodeKey()
			NearbyConnectionManager.shared.stopDeviceDiscovery()
			self.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
		}
		viewModel.onRetry = { [weak self] in
			self?.viewModel.state = .scanning
		}
		viewModel.onToggleQRCode = { [weak self] in
			guard let self = self else { return }
			self.viewModel.showQRCode.toggle()
			if self.viewModel.showQRCode && self.viewModel.qrCodeImage == nil {
				self.generateQRCode()
			}
		}
	}

	private func loadAttachments() {
		guard let item = self.extensionContext?.inputItems.first as? NSExtensionItem,
		      let attachments = item.attachments, !attachments.isEmpty else {
			let cancelError = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)
			self.extensionContext?.cancelRequest(withError: cancelError)
			return
		}

		for provider in attachments {
			provider.loadItem(forTypeIdentifier: UTType.url.identifier) { [weak self] data, _ in
				guard let self = self else { return }
				var resolved: URL?
				if let urlData = data as? Data {
					resolved = URL(dataRepresentation: urlData, relativeTo: nil, isAbsolute: false)
				} else if let url = data as? NSURL {
					resolved = url as URL
				}
				guard let url = resolved else { return }
				DispatchQueue.main.async {
					self.urls.append(url)
					if self.urls.count == attachments.count {
						self.urlsReady()
					}
				}
			}
		}
	}

	private func urlsReady() {
		if urls.count == 1 {
			viewModel.summaryTitle = urls[0].lastPathComponent
		} else {
			viewModel.summaryTitle = "\(urls.count) items"
		}

		NearbyConnectionManager.shared.onDiscoveryStateChanged = { [weak self] errorMessage in
			self?.viewModel.discoveryError = errorMessage
		}
		NearbyConnectionManager.shared.addShareExtensionDelegate(self)
		NearbyConnectionManager.shared.startDeviceDiscovery()
	}

	private func startTransfer(to device: RemoteDeviceInfo) {
		guard chosenDevice == nil, let deviceID = device.id else { return }
		chosenDevice = device
		viewModel.state = .transferring(device: device, progress: 0, status: "Connecting…")
		NearbyConnectionManager.shared.startOutgoingTransfer(deviceID: deviceID, delegate: self, urls: urls)
	}

	private func generateQRCode() {
		let key = NearbyConnectionManager.shared.generateQrCodeKey()
		let qrData = "https://quickshare.google/qrcode?key=\(key)"
		let doc = try? QRCode.Document(utf8String: qrData, errorCorrection: .low)
		if let cgImage = try? doc?.cgImage(CGSize(width: 340, height: 340)) {
			viewModel.qrCodeImage = NSImage(cgImage: cgImage, size: NSSize(width: 170, height: 170))
		}
	}

	// MARK: - ShareExtensionDelegate

	func addDevice(device: RemoteDeviceInfo) {
		DispatchQueue.main.async {
			if !self.viewModel.devices.contains(where: { $0.id == device.id }) {
				self.viewModel.devices.append(device)
			}
		}
	}

	func removeDevice(id: String) {
		DispatchQueue.main.async {
			self.viewModel.devices.removeAll { $0.id == id }
		}
	}

	func startTransferWithQrCode(device: RemoteDeviceInfo) {
		DispatchQueue.main.async {
			guard self.chosenDevice == nil else { return }
			self.viewModel.showQRCode = false
			self.startTransfer(to: device)
		}
	}

	func connectionWasEstablished(pinCode: String) {
		DispatchQueue.main.async {
			guard let device = self.chosenDevice else { return }
			self.viewModel.state = .transferring(device: device, progress: 0, status: "Waiting for acceptance…")
		}
	}

	func connectionFailed(with error: Error) {
		DispatchQueue.main.async {
			self.chosenDevice = nil
			self.viewModel.state = .failed(message: error.localizedDescription)
		}
	}

	func transferAccepted() {
		DispatchQueue.main.async {
			guard let device = self.chosenDevice else { return }
			self.viewModel.state = .transferring(device: device, progress: 0, status: "Sending…")
		}
	}

	func transferProgress(progress: Double) {
		DispatchQueue.main.async {
			guard let device = self.chosenDevice else { return }
			self.viewModel.state = .transferring(device: device, progress: progress, status: "\(Int(progress * 100))%")
		}
	}

	func transferFinished() {
		DispatchQueue.main.async {
			guard let device = self.chosenDevice else { return }
			self.viewModel.state = .completed(device: device)
		}
	}
}
