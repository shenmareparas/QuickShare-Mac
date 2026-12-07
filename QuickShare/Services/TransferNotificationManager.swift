//
//  TransferNotificationManager.swift
//  QuickShare
//
//  Manages AirDrop-style macOS notifications for incoming transfer consent
//  ("Decline" / "Accept") and completion ("Show in Finder" / "Open").
//  Live progress is rendered in TransferProgressHUD so macOS does not re-pop
//  notification banners on every progress tick.
//

import Cocoa
import UserNotifications
import QuickShareKit

final class TransferNotificationManager {
	static let shared = TransferNotificationManager()

	enum Category {
		static let incomingConsent = "INCOMING_TRANSFERS"
		static let complete = "TRANSFER_COMPLETE"
		static let completeLink = "TRANSFER_COMPLETE_LINK"
		static let info = "INFO"
	}

	enum Action {
		static let accept = "ACCEPT"
		static let decline = "DECLINE"
		static let showInFinder = "SHOW_IN_FINDER"
		static let openFile = "OPEN_FILE"
		static let openLink = "OPEN_LINK"
	}

	private let center = UNUserNotificationCenter.current()

	private init() {}

	// MARK: - Registration

	func registerCategories() {
		let consentCategory = UNNotificationCategory(
			identifier: Category.incomingConsent,
			actions: [
				UNNotificationAction(identifier: Action.decline, title: NSLocalizedString("Decline", comment: ""), options: [.destructive]),
				UNNotificationAction(identifier: Action.accept, title: NSLocalizedString("Accept", comment: ""), options: [])
			],
			intentIdentifiers: []
		)
		let completeCategory = UNNotificationCategory(
			identifier: Category.complete,
			actions: [
				UNNotificationAction(identifier: Action.showInFinder, title: NSLocalizedString("Notification.ShowInFinder", value: "Show in Finder", comment: ""), options: [.foreground]),
				UNNotificationAction(identifier: Action.openFile, title: NSLocalizedString("Notification.Open", value: "Open", comment: ""), options: [.foreground])
			],
			intentIdentifiers: []
		)
		let completeLinkCategory = UNNotificationCategory(
			identifier: Category.completeLink,
			actions: [
				UNNotificationAction(identifier: Action.openLink, title: NSLocalizedString("Notification.Open", value: "Open", comment: ""), options: [.foreground])
			],
			intentIdentifiers: []
		)
		let infoCategory = UNNotificationCategory(identifier: Category.info, actions: [], intentIdentifiers: [])

		center.setNotificationCategories([
			consentCategory,
			completeCategory,
			completeLinkCategory,
			infoCategory
		])
	}

	// MARK: - Identifiers

	private func notificationID(for transferID: String, direction: TransferDirection) -> String {
		switch direction {
		case .receiving: return "transfer_in_\(transferID)"
		case .sending: return "transfer_out_\(transferID)"
		}
	}

	// MARK: - Consent

	func postIncomingConsent(for transfer: TransferMetadata, from device: RemoteDeviceInfo) {
		let notifID = notificationID(for: transfer.id, direction: .receiving)
		let totalBytes = transfer.files.reduce(Int64(0)) { $0 + $1.size }
		let detail = consentDescription(for: transfer, from: device)

		let content = UNMutableNotificationContent()
		content.title = device.name
		content.body = detail
		content.sound = .default
		content.categoryIdentifier = Category.incomingConsent
		content.userInfo = [
			"transferID": transfer.id,
			"direction": "incoming",
			"deviceName": device.name,
			"state": "consent",
			"detail": detail,
			"totalBytes": totalBytes
		]
		NDNotificationCenterHackery.configureAirDropStyle(content)

		let request = UNNotificationRequest(identifier: notifID, content: content, trigger: nil)
		center.add(request)
	}

	// MARK: - Completion & Failure

	func postReceivedFiles(id: String, deviceName: String, fileURLs: [URL]) {
		let notifID = notificationID(for: id, direction: .receiving)

		let content = UNMutableNotificationContent()
		content.title = String(format: NSLocalizedString("Notification.ReceivedFrom", value: "Received from %@", comment: ""), deviceName)
		if fileURLs.count == 1, let first = fileURLs.first {
			content.body = first.lastPathComponent
		} else {
			content.body = String(format: NSLocalizedString("History.NFiles", value: "%d files", comment: ""), fileURLs.count)
		}
		content.sound = .default
		content.categoryIdentifier = Category.complete
		content.userInfo = [
			"transferID": id,
			"direction": "incoming",
			"deviceName": deviceName,
			"state": "complete",
			"filePaths": fileURLs.map { $0.path }
		]
		NDNotificationCenterHackery.configureAirDropStyle(content)

		let request = UNNotificationRequest(identifier: notifID, content: content, trigger: nil)
		center.add(request)
	}

	func postSent(id: String, deviceName: String, summary: String, isClipboard: Bool) {
		let notifID = notificationID(for: id, direction: .sending)

		let content = UNMutableNotificationContent()
		if isClipboard {
			content.title = NSLocalizedString("ClipboardSent.Title", value: "Clipboard sent", comment: "")
			content.body = String(format: NSLocalizedString("Notification.SentTo", value: "Sent to %@", comment: ""), deviceName)
		} else {
			content.title = String(format: NSLocalizedString("Notification.SentTo", value: "Sent to %@", comment: ""), deviceName)
			content.body = summary
		}
		content.sound = .default
		content.categoryIdentifier = Category.info
		content.userInfo = [
			"transferID": id,
			"direction": "outgoing",
			"deviceName": deviceName,
			"state": "complete"
		]

		let request = UNNotificationRequest(identifier: notifID, content: content, trigger: nil)
		center.add(request)
	}

	func postFailure(id: String, direction: TransferDirection, deviceName: String, message: String) {
		let notifID = notificationID(for: id, direction: direction)

		let content = UNMutableNotificationContent()
		switch direction {
		case .receiving:
			content.title = String(format: NSLocalizedString("TransferError", value: "Failed to receive from %@", comment: ""), deviceName)
		case .sending:
			content.title = String(format: NSLocalizedString("Notification.FailedToSend", value: "Failed to send to %@", comment: ""), deviceName)
		}
		content.body = message
		content.categoryIdentifier = Category.info

		let request = UNNotificationRequest(identifier: notifID, content: content, trigger: nil)
		center.add(request)
	}

	func clearTransferNotification(id: String, direction: TransferDirection) {
		let notifID = notificationID(for: id, direction: direction)
		center.removeDeliveredNotifications(withIdentifiers: [notifID])
	}

	func postInfo(title: String, body: String, linkURL: String? = nil) {
		let content = UNMutableNotificationContent()
		content.title = title
		content.body = body
		if let linkURL = linkURL {
			content.categoryIdentifier = Category.completeLink
			content.userInfo = ["linkURL": linkURL]
			NDNotificationCenterHackery.configureAirDropStyle(content)
		} else {
			content.categoryIdentifier = Category.info
		}
		center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
	}

	// MARK: - Response Handling

	func handleResponse(
		_ response: UNNotificationResponse,
		onIncomingConsent: (_ transferID: String, _ accepted: Bool) -> Void,
		completionHandler: @escaping () -> Void
	) {
		let userInfo = response.notification.request.content.userInfo
		let action = response.actionIdentifier

		switch action {
		case Action.accept, Action.decline:
			if let transferID = userInfo["transferID"] as? String {
				let accepted = (action == Action.accept)
				clearTransferNotification(id: transferID, direction: .receiving)
				onIncomingConsent(transferID, accepted)
			}

		case Action.showInFinder:
			if let paths = userInfo["filePaths"] as? [String] {
				let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
				if !urls.isEmpty {
					NSWorkspace.shared.activateFileViewerSelecting(urls)
				}
			}

		case Action.openFile:
			if let paths = userInfo["filePaths"] as? [String], let first = paths.first {
				let url = URL(fileURLWithPath: first)
				if FileManager.default.fileExists(atPath: url.path) {
					NSWorkspace.shared.open(url)
				}
			}

		case Action.openLink:
			if let link = userInfo["linkURL"] as? String, let url = URL(string: link) {
				NSWorkspace.shared.open(url)
			}

		default:
			break
		}

		completionHandler()
	}

	// MARK: - Formatting

	private func consentDescription(for transfer: TransferMetadata, from device: RemoteDeviceInfo) -> String {
		if transfer.isTextMessage {
			return NSLocalizedString("Notification.ConsentText", value: "Wants to share text (copied to clipboard)", comment: "")
		}
		if let link = transfer.textDescription {
			return String(format: NSLocalizedString("Notification.ConsentLink", value: "Wants to share a link: %@", comment: ""), link)
		}
		if transfer.files.count == 1 {
			let file = transfer.files[0]
			return String(
				format: NSLocalizedString("Notification.ConsentFile", value: "Wants to share “%@” (%@)", comment: ""),
				file.name,
				TransferFormat.bytes(file.size)
			)
		}
		let totalSize = transfer.files.reduce(Int64(0)) { $0 + $1.size }
		return String(
			format: NSLocalizedString("Notification.ConsentFiles", value: "Wants to share %d files (%@)", comment: ""),
			transfer.files.count,
			TransferFormat.bytes(totalSize)
		)
	}
}
