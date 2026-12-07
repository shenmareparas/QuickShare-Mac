//
//  NotificationViewController.swift
//  NotificationExtension
//
//  Renders a native macOS progress bar and transfer metadata when a
//  QuickShare transfer notification is expanded.
//

import Cocoa
import SwiftUI
import UserNotifications
import UserNotificationsUI

@objc(NotificationViewController)
final class NotificationViewController: NSViewController, UNNotificationContentExtension {
	private let model = NotificationTransferModel()
	private var hostingView: NSHostingView<NotificationTransferView>?

	override func loadView() {
		let root = NotificationTransferView(model: model)
		let host = NSHostingView(rootView: root)
		host.translatesAutoresizingMaskIntoConstraints = false
		self.hostingView = host
		self.view = host
		preferredContentSize = NSSize(width: 340, height: 84)
	}

	func didReceive(_ notification: UNNotification) {
		model.update(from: notification.request.content)
		let targetHeight: CGFloat = model.state == "progress" ? 90 : 72
		preferredContentSize = NSSize(width: 340, height: targetHeight)
	}
}

private final class NotificationTransferModel: ObservableObject {
	@Published var state: String = "progress"
	@Published var heading: String = ""
	@Published var detail: String = ""
	@Published var direction: String = "incoming"
	@Published var fraction: Double = 0
	@Published var percent: Int = 0
	@Published var transferredBytes: Int64 = 0
	@Published var totalBytes: Int64 = 0
	@Published var speedText: String = ""
	@Published var timeLeftText: String = ""

	private static let byteFormatter: ByteCountFormatter = {
		let formatter = ByteCountFormatter()
		formatter.countStyle = .file
		formatter.allowedUnits = [.useKB, .useMB, .useGB]
		return formatter
	}()

	func update(from content: UNNotificationContent) {
		let info = content.userInfo
		state = (info["state"] as? String) ?? "progress"
		direction = (info["direction"] as? String) ?? "incoming"
		heading = (info["heading"] as? String) ?? content.title
		detail = (info["detail"] as? String) ?? content.body
		fraction = min(1, max(0, (info["fraction"] as? Double) ?? 0))
		percent = (info["percent"] as? Int) ?? Int((fraction * 100).rounded())
		transferredBytes = (info["transferredBytes"] as? Int64) ?? Int64((info["transferredBytes"] as? Int) ?? 0)
		totalBytes = (info["totalBytes"] as? Int64) ?? Int64((info["totalBytes"] as? Int) ?? 0)
		speedText = (info["speedText"] as? String) ?? ""
		timeLeftText = (info["timeLeftText"] as? String) ?? ""
	}

	var sizeSummary: String {
		guard totalBytes > 0 else { return "" }
		let total = Self.byteFormatter.string(fromByteCount: totalBytes)
		if state == "progress" {
			let transferred = Self.byteFormatter.string(fromByteCount: transferredBytes)
			return "\(transferred) of \(total)"
		}
		return total
	}

	var rateSummary: String {
		if !speedText.isEmpty && !timeLeftText.isEmpty {
			return "\(speedText) · \(timeLeftText)"
		}
		return speedText
	}
}

private struct NotificationTransferView: View {
	@ObservedObject var model: NotificationTransferModel

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			HStack(spacing: 8) {
				Image(systemName: model.direction == "outgoing" ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
					.font(.system(size: 16, weight: .semibold))
					.foregroundStyle(Color.accentColor)

				Text(model.detail.isEmpty ? model.heading : model.detail)
					.font(.system(size: 12, weight: .medium))
					.lineLimit(1)
					.truncationMode(.middle)

				Spacer()

				if model.state == "progress" {
					Text("\(model.percent)%")
						.font(.system(size: 12, weight: .semibold).monospacedDigit())
						.foregroundStyle(.secondary)
				}
			}

			if model.state == "progress" {
				ProgressView(value: model.fraction)
					.progressViewStyle(.linear)

				HStack {
					if !model.sizeSummary.isEmpty {
						Text(model.sizeSummary)
							.font(.system(size: 11).monospacedDigit())
							.foregroundStyle(.secondary)
					}
					Spacer()
					if !model.rateSummary.isEmpty {
						Text(model.rateSummary)
							.font(.system(size: 11).monospacedDigit())
							.foregroundStyle(.secondary)
					}
				}
			} else if !model.sizeSummary.isEmpty {
				Text(model.sizeSummary)
					.font(.system(size: 11).monospacedDigit())
					.foregroundStyle(.secondary)
			}
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 10)
		.frame(maxWidth: .infinity, alignment: .leading)
	}
}
