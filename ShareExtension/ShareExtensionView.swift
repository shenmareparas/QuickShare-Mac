//
//  ShareExtensionView.swift
//  ShareExtension
//
//  Modern SwiftUI + Liquid Glass UI for the Finder Share Extension.
//

import SwiftUI
import QuickShareKit

enum ShareExtensionState {
	case scanning
	case transferring(device: RemoteDeviceInfo, progress: Double, status: String)
	case completed(device: RemoteDeviceInfo)
	case failed(message: String)
}

final class ShareExtensionViewModel: ObservableObject {
	@Published var summaryTitle: String = "Preparing…"
	@Published var devices: [RemoteDeviceInfo] = []
	@Published var state: ShareExtensionState = .scanning
	@Published var showQRCode: Bool = false
	@Published var qrCodeImage: NSImage?
	@Published var discoveryError: String?

	var onSelectDevice: ((RemoteDeviceInfo) -> Void)?
	var onCancel: (() -> Void)?
	var onDone: (() -> Void)?
	var onRetry: (() -> Void)?
	var onToggleQRCode: (() -> Void)?

	func deviceSymbol(for type: RemoteDeviceInfo.DeviceType) -> String {
		switch type {
		case .phone: return "iphone"
		case .tablet: return "ipad"
		case .computer: return "laptopcomputer"
		default: return "questionmark.app"
		}
	}
}

struct ShareExtensionView: View {
	@ObservedObject var viewModel: ShareExtensionViewModel

	var body: some View {
		VStack(spacing: 0) {
			headerBar

			Divider()

			Group {
				if viewModel.showQRCode {
					qrCodeView
				} else {
					mainContent
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.padding(16)

			Divider()

			footerBar
		}
		.frame(width: 400, height: 340)
	}

	private var headerBar: some View {
		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 2) {
				Text("QuickShare")
					.font(.headline)
				Text(viewModel.summaryTitle)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}

			Spacer()

			Button {
				viewModel.onToggleQRCode?()
			} label: {
				Label(viewModel.showQRCode ? "Devices" : "QR Code", systemImage: viewModel.showQRCode ? "antenna.radiowaves.left.and.right" : "qrcode")
					.font(.caption.weight(.medium))
			}
			.buttonStyle(.glass)
			.controlSize(.small)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
	}

	@ViewBuilder
	private var mainContent: some View {
		switch viewModel.state {
		case .scanning:
			if viewModel.devices.isEmpty {
				ContentUnavailableView {
					Label("Scanning for Devices…", systemImage: "antenna.radiowaves.left.and.right")
				} description: {
					if let discoveryError = viewModel.discoveryError {
						Text("Local network discovery unavailable (\(discoveryError)). Check System Settings > Privacy & Security > Local Network, or use QR Code.")
					} else {
						Text("Make sure Quick Share is open on your Android device (or tap QR Code to scan).")
					}
				} actions: {
					ProgressView()
						.controlSize(.small)
				}
			} else {
				ScrollView {
					VStack(spacing: 8) {
						ForEach(viewModel.devices, id: \.id) { device in
							Button {
								viewModel.onSelectDevice?(device)
							} label: {
								HStack(spacing: 12) {
									Image(systemName: viewModel.deviceSymbol(for: device.type))
										.font(.title2)
										.frame(width: 28)
									VStack(alignment: .leading, spacing: 2) {
										Text(device.name)
											.font(.subheadline.weight(.medium))
										Text("Click to send")
											.font(.caption)
											.foregroundStyle(.secondary)
									}
									Spacer()
									Image(systemName: "arrow.up.circle.fill")
										.foregroundStyle(.tint)
								}
								.padding(10)
								.contentShape(Rectangle())
							}
							.buttonStyle(.plain)
							.glassEffect(.regular, in: .rect(cornerRadius: 12))
						}
					}
				}
			}

		case .transferring(let device, let progress, let status):
			VStack(spacing: 14) {
				Image(systemName: viewModel.deviceSymbol(for: device.type))
					.font(.system(size: 40))
					.foregroundStyle(.tint)
				Text("Sending to \(device.name)")
					.font(.headline)
				ProgressView(value: progress)
					.progressViewStyle(.linear)
					.frame(maxWidth: 260)
				Text(status)
					.font(.caption)
					.foregroundStyle(.secondary)
			}

		case .completed(let device):
			VStack(spacing: 12) {
				Image(systemName: "checkmark.circle.fill")
					.font(.system(size: 44))
					.foregroundStyle(.green)
				Text("Sent to \(device.name)")
					.font(.headline)
			}

		case .failed(let message):
			VStack(spacing: 12) {
				Image(systemName: "exclamationmark.triangle.fill")
					.font(.system(size: 40))
					.foregroundStyle(.red)
				Text("Transfer Failed")
					.font(.headline)
				Text(message)
					.font(.caption)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
				Button("Try Again") {
					viewModel.onRetry?()
				}
				.buttonStyle(.glassProminent)
			}
		}
	}

	private var qrCodeView: some View {
		VStack(spacing: 10) {
			if let image = viewModel.qrCodeImage {
				Image(nsImage: image)
					.interpolation(.none)
					.resizable()
					.scaledToFit()
					.frame(width: 170, height: 170)
					.padding(10)
					.background(Color.white)
					.clipShape(RoundedRectangle(cornerRadius: 12))
			} else {
				ProgressView()
			}
			Text("Scan with your Android camera to connect")
				.font(.caption)
				.foregroundStyle(.secondary)
		}
	}

	private var footerBar: some View {
		HStack {
			Spacer()
			switch viewModel.state {
			case .completed:
				Button("Done") {
					viewModel.onDone?()
				}
				.buttonStyle(.glassProminent)
			default:
				Button("Cancel") {
					viewModel.onCancel?()
				}
				.buttonStyle(.glass)
			}
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
	}
}
