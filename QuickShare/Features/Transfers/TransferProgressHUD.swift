//
//  TransferProgressHUD.swift
//  QuickShare
//
//  AirDrop-style floating macOS notification-banner HUD anchored in the
//  top-right corner during active transfers, using a native AppKit
//  NSProgressIndicator bar and a Cancel button.
//

import Cocoa
import SwiftUI

final class TransferProgressHUDController {
	static let shared = TransferProgressHUDController()

	var onAcceptTransfer: ((String) -> Void)?
	var onDeclineTransfer: ((String) -> Void)?
	var onCancelTransfer: ((String) -> Void)?

	private let store = TransferHUDStore()
	private var panel: NSPanel?
	private var isSuppressedByPopover = false

	private init() {}

	func setSuppressedByPopover(_ suppressed: Bool) {
		isSuppressedByPopover = suppressed
		syncVisibility()
	}

	func update(transfers: [TransferDisplay]) {
		store.transfers = transfers
		syncVisibility()
	}

	func updatePending(_ pending: [PendingTransferInfo]) {
		store.pendingIncoming = pending
		syncVisibility()
	}

	private func syncVisibility() {
		if (store.transfers.isEmpty && store.pendingIncoming.isEmpty) || isSuppressedByPopover {
			panel?.orderOut(nil)
			return
		}
		ensurePanel()
		positionPanel()
		panel?.orderFrontRegardless()
		DispatchQueue.main.async { [weak self] in
			guard let self = self,
			      let panel = self.panel,
			      panel.isVisible else { return }
			self.positionPanel()
		}
	}

	private func ensurePanel() {
		guard panel == nil else { return }
		let view = TransferProgressHUDView(
			store: store,
			onAccept: { [weak self] id in
				self?.onAcceptTransfer?(id)
			},
			onDecline: { [weak self] id in
				self?.onDeclineTransfer?(id)
			},
			onCancel: { [weak self] id in
				self?.onCancelTransfer?(id)
			}
		)
		let hosting = NSHostingView(rootView: view)
		let newPanel = HUDPanel(
			contentRect: NSRect(x: 0, y: 0, width: 344, height: 92),
			styleMask: [.borderless, .nonactivatingPanel],
			backing: .buffered,
			defer: false
		)
		newPanel.becomesKeyOnlyIfNeeded = true
		newPanel.level = .floating
		newPanel.backgroundColor = .clear
		newPanel.isOpaque = false
		newPanel.hasShadow = true
		newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
		newPanel.isMovableByWindowBackground = true
		newPanel.contentView = hosting
		panel = newPanel
	}

	private func positionPanel() {
		guard let panel = panel, let screen = NSScreen.screens.first ?? NSScreen.main else { return }
		panel.contentView?.layoutSubtreeIfNeeded()
		let fittingSize = panel.contentView?.fittingSize ?? NSSize(width: 344, height: 92)
		let width: CGFloat = 344
		let height = max(78, fittingSize.height)
		let visible = screen.visibleFrame
		let origin = NSPoint(
			x: visible.maxX - width - 16,
			y: visible.maxY - height - 12
		)
		panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
	}
}

private final class HUDPanel: NSPanel {
	override var canBecomeKey: Bool { true }
}

private final class TransferHUDStore: ObservableObject {
	@Published var pendingIncoming: [PendingTransferInfo] = []
	@Published var transfers: [TransferDisplay] = []
}

private struct NativeProgressBar: NSViewRepresentable {
	let fraction: Double
	let indeterminate: Bool

	func makeNSView(context: Context) -> NSProgressIndicator {
		let bar = NSProgressIndicator()
		bar.style = .bar
		bar.controlSize = .regular
		bar.minValue = 0
		bar.maxValue = 1
		bar.isIndeterminate = indeterminate
		bar.doubleValue = fraction
		if indeterminate {
			bar.startAnimation(nil)
		}
		return bar
	}

	func updateNSView(_ bar: NSProgressIndicator, context: Context) {
		if bar.isIndeterminate != indeterminate {
			bar.isIndeterminate = indeterminate
			if indeterminate {
				bar.startAnimation(nil)
			} else {
				bar.stopAnimation(nil)
			}
		}
		if !indeterminate {
			bar.doubleValue = fraction
		}
	}
}

private struct TransferProgressHUDView: View {
	@ObservedObject var store: TransferHUDStore
	let onAccept: (String) -> Void
	let onDecline: (String) -> Void
	let onCancel: (String) -> Void

	var body: some View {
		VStack(spacing: 8) {
			ForEach(store.pendingIncoming) { pending in
				PendingConsentHUDCard(
					pending: pending,
					onAccept: { onAccept(pending.id) },
					onDecline: { onDecline(pending.id) }
				)
			}
			ForEach(store.transfers, id: \.id) { transfer in
				TransferHUDCard(transfer: transfer, onCancel: {
					onCancel(transfer.id)
				})
			}
		}
		.padding(12)
		.frame(width: 344)
		.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
	}
}

private struct PendingConsentHUDCard: View {
	let pending: PendingTransferInfo
	let onAccept: () -> Void
	let onDecline: () -> Void

	private var appIcon: NSImage {
		NSApp.applicationIconImage ?? NSImage()
	}

	var body: some View {
		HStack(alignment: .top, spacing: 10) {
			ZStack(alignment: .bottomTrailing) {
				Image(nsImage: appIcon)
					.resizable()
					.frame(width: 38, height: 38)
					.clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

				Image(systemName: "arrow.down.circle.fill")
					.font(.system(size: 14, weight: .semibold))
					.foregroundStyle(.white, Color.accentColor)
					.offset(x: 3, y: 3)
			}
			.padding(.top, 2)

			VStack(alignment: .leading, spacing: 6) {
				Text(pending.deviceName)
					.font(.system(size: 13, weight: .semibold))
					.lineLimit(1)

				Text(pending.description)
					.font(.system(size: 12))
					.foregroundStyle(.secondary)
					.lineLimit(2)
					.fixedSize(horizontal: false, vertical: true)

				HStack(spacing: 8) {
					Spacer()
					Button(NSLocalizedString("Decline", comment: ""), action: onDecline)
						.buttonStyle(.glass)
						.controlSize(.small)
					Button(NSLocalizedString("Accept", comment: ""), action: onAccept)
						.buttonStyle(.glassProminent)
						.controlSize(.small)
				}
				.padding(.top, 2)
			}
		}
	}
}

private struct TransferHUDCard: View {
	let transfer: TransferDisplay
	let onCancel: () -> Void

	private var isSending: Bool {
		transfer.direction == .sending
	}

	private var appIcon: NSImage {
		NSApp.applicationIconImage ?? NSImage()
	}

	var body: some View {
		HStack(alignment: .top, spacing: 10) {
			ZStack(alignment: .bottomTrailing) {
				Image(nsImage: appIcon)
					.resizable()
					.frame(width: 38, height: 38)
					.clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

				Image(systemName: isSending ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
					.font(.system(size: 14, weight: .semibold))
					.foregroundStyle(.white, Color.accentColor)
					.offset(x: 3, y: 3)
			}
			.padding(.top, 2)

			VStack(alignment: .leading, spacing: 5) {
				HStack(alignment: .firstTextBaseline) {
					Text(transfer.heading)
						.font(.system(size: 13, weight: .semibold))
						.lineLimit(1)
					Spacer(minLength: 6)
					Button(NSLocalizedString("Cancel", comment: ""), action: onCancel)
						.font(.system(size: 11, weight: .medium))
						.buttonStyle(.bordered)
						.controlSize(.small)
				}

				if !transfer.detail.isEmpty {
					Text(transfer.detail)
						.font(.system(size: 12))
						.foregroundStyle(.secondary)
						.lineLimit(1)
						.truncationMode(.middle)
				}

				NativeProgressBar(
					fraction: transfer.fraction,
					indeterminate: transfer.total <= 0
				)
				.frame(height: 12)

				HStack {
					Text(transfer.percentText)
						.font(.system(size: 11).monospacedDigit())
						.foregroundStyle(.secondary)
					Spacer()
					if let rateText = transfer.rateText {
						Text(rateText)
							.font(.system(size: 11).monospacedDigit())
							.foregroundStyle(.secondary)
					}
				}
			}
		}
	}
}
