//
//  PopoverViewModel.swift
//  QuickShare
//
//  Observable state bridging NearbyConnectionManager, TransferController,
//  HistoryStore, and AppSettings to the SwiftUI menu bar popover.
//

import Foundation
import Combine
import AppKit
import CoreImage.CIFilterBuiltins
import QuickShareKit

enum PopoverTab: String, CaseIterable, Identifiable {
	case send = "Send"
	case history = "History"

	var id: String { rawValue }
}

final class PopoverViewModel: ObservableObject {
	static let shared = PopoverViewModel()

	@Published var discoveredDevices: [RemoteDeviceInfo] = []
	@Published var activeTransfers: [TransferDisplay] = []
	@Published var pendingIncoming: [PendingTransferInfo] = []
	@Published var stagedFileURLs: [URL] = []
	@Published var isDropTargeted: Bool = false
	@Published var selectedTab: PopoverTab = .send
	@Published var statusBanner: String?
	@Published var discoveryError: String?
	@Published var showQRCode: Bool = false
	@Published var qrCodeImage: NSImage?

	var onAcceptTransfer: ((String) -> Void)?
	var onDeclineTransfer: ((String) -> Void)?
	var onCancelTransfer: ((String) -> Void)?
	var onSendFiles: (([URL], RemoteDeviceInfo) -> Bool)?
	var onSendClipboard: ((RemoteDeviceInfo) -> Bool)?
	var onOpenPreferences: (() -> Void)?
	var onQuit: (() -> Void)?

	private var bannerTask: Task<Void, Never>?

	private init() {}

	func refreshDevices() {
		discoveredDevices = NearbyConnectionManager.shared.discoveredDevices
	}

	func toggleQRCode() {
		if showQRCode {
			closeQRCode()
		} else {
			let key = NearbyConnectionManager.shared.generateQrCodeKey()
			qrCodeImage = renderQRCode("https://quickshare.google/qrcode?key=\(key)")
			showQRCode = true
		}
	}

	func closeQRCode() {
		guard showQRCode || qrCodeImage != nil else { return }
		showQRCode = false
		qrCodeImage = nil
		NearbyConnectionManager.shared.clearQrCodeKey()
	}

	func handleQrCodeDeviceFound(_ device: RemoteDeviceInfo) {
		closeQRCode()
		refreshDevices()
		if !stagedFileURLs.isEmpty {
			sendStagedFiles(to: device)
		} else {
			showBanner("Found \(device.name) via QR code")
		}
	}

	private func renderQRCode(_ string: String) -> NSImage? {
		let filter = CIFilter.qrCodeGenerator()
		filter.message = Data(string.utf8)
		filter.correctionLevel = "L"
		guard let output = filter.outputImage else { return nil }
		let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
		let context = CIContext()
		guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
		return NSImage(cgImage: cgImage, size: NSSize(width: 150, height: 150))
	}

	func stageFiles(_ urls: [URL]) {
		let valid = urls.filter { $0.isFileURL }
		guard !valid.isEmpty else { return }
		stagedFileURLs = valid
		selectedTab = .send
	}

	func clearStagedFiles() {
		stagedFileURLs.removeAll()
	}

	func sendStagedFiles(to device: RemoteDeviceInfo) {
		guard !stagedFileURLs.isEmpty else {
			openFilePicker(for: device)
			return
		}
		let urls = stagedFileURLs
		stagedFileURLs.removeAll()
		sendFiles(urls, to: device)
	}

	func sendFiles(_ urls: [URL], to device: RemoteDeviceInfo) {
		guard !urls.isEmpty, let deviceID = device.id else { return }
		let started = onSendFiles?(urls, device)
			?? NearbyConnectionManager.shared.startOutgoingTransfer(deviceID: deviceID, delegate: nil, urls: urls)
		if started {
			showBanner("Sending \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items") to \(device.name)")
		} else {
			showBanner("Could not start transfer to \(device.name)")
		}
	}

	func openFilePicker(for device: RemoteDeviceInfo? = nil) {
		NearbyConnectionManager.shared.startDeviceDiscovery()
		defer { NearbyConnectionManager.shared.stopDeviceDiscovery() }
		let panel = NSOpenPanel()
		panel.canChooseFiles = true
		panel.canChooseDirectories = false
		panel.allowsMultipleSelection = true
		panel.prompt = NSLocalizedString("SendFiles.Prompt", value: "Send", comment: "")
		NSApp.activate(ignoringOtherApps: true)
		guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
		if let device = device {
			sendFiles(panel.urls, to: device)
		} else {
			stageFiles(panel.urls)
		}
	}

	func sendClipboard(to device: RemoteDeviceInfo) {
		guard let raw = NSPasteboard.general.string(forType: .string), !raw.isEmpty else {
			showBanner("Clipboard is empty")
			return
		}
		if let onSendClipboard = onSendClipboard {
			if onSendClipboard(device) {
				showBanner("Sent clipboard to \(device.name)")
			} else {
				showBanner("Could not send clipboard to \(device.name)")
			}
			return
		}
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		let isURL: Bool
		if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
			isURL = true
		} else {
			isURL = false
		}
		guard let deviceID = device.id else { return }
		if NearbyConnectionManager.shared.sendText(raw, isURL: isURL, toDeviceID: deviceID) {
			let preview = String(trimmed.prefix(32))
			HistoryStore.shared.record(
				kind: isURL ? .sentLink : .sentText,
				title: isURL ? (URL(string: trimmed)?.host ?? preview) : preview,
				payload: raw,
				deviceName: device.name
			)
			showBanner("Sent clipboard to \(device.name)")
		} else {
			showBanner("Could not send clipboard to \(device.name)")
		}
	}

	func openReceivedFilesFolder() {
		NSWorkspace.shared.open(ReceivedFiles.directory)
	}

	func revealHistoryItem(_ item: HistoryItem) {
		if item.kind.isFile, let payload = item.payload {
			let paths = payload.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
			if !paths.isEmpty {
				NSWorkspace.shared.activateFileViewerSelecting(paths)
			}
		} else if item.kind.isLink, let payload = item.payload, let url = URL(string: payload) {
			NSWorkspace.shared.open(url)
		} else if let payload = item.payload {
			NSPasteboard.general.clearContents()
			NSPasteboard.general.setString(payload, forType: .string)
			showBanner("Copied to clipboard")
		}
	}

	func deviceSymbol(for type: RemoteDeviceInfo.DeviceType) -> String {
		switch type {
		case .phone: return "iphone"
		case .tablet: return "ipad"
		case .computer: return "laptopcomputer"
		default: return "questionmark.app"
		}
	}

	private func showBanner(_ message: String) {
		bannerTask?.cancel()
		statusBanner = message
		bannerTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: 2_800_000_000)
			if !Task.isCancelled {
				self?.statusBanner = nil
			}
		}
	}
}

struct PendingTransferInfo: Identifiable {
	let id: String
	let deviceName: String
	let description: String
	let deviceID: String
}
