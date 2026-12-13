//
//  AppDelegate.swift
//  QuickShare
//
//  Menu bar app for Google Quick Share (Nearby Share) on macOS.
//  - received text is copied straight to the clipboard
//  - received links open in the default browser
//  - incoming transfers are accepted from a notification (no PIN)
//  - files and the clipboard can be pushed back to Android
//

import Cocoa
import SwiftUI
import UserNotifications
import QuickShareKit

@objc(AppDelegate)
class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSMenuDelegate, NSPopoverDelegate, MainAppDelegate {
	private var statusItem:NSStatusItem?
	private var popover:NSPopover?
	private var contextMenu:NSMenu?
	private var clipboardMenu:NSMenu?
	private var historyMenu:NSMenu?
	/// The transfer cards currently inserted into the status menu, in order.
	private var transferItems:[NSMenuItem]=[]
	private var transferCards:[String:TransferCard]=[:]
	/// Where the transfer section starts: right after the separator that
	/// follows the "This Mac" row.
	private let transferSectionIndex=3
	private var statusMenuIsOpen=false
	private var transferRefreshTimer:Timer?
	private var visibilityMenuItem:NSMenuItem?
	private var activeIncomingTransfers:[String:TransferInfo]=[:]
	private var lastTextReceivedFrom:RemoteDeviceInfo?
	/// Info about an outgoing transfer we started, keyed by device id, so the
	/// matching completion event can be turned into a history entry.
	private var pendingOutgoing:[String:PendingOutgoing]=[:]

	// MARK: - Lifecycle

	func applicationDidFinishLaunching(_ aNotification: Notification) {
		buildStatusMenu()

		let nc=UNUserNotificationCenter.current()
		nc.delegate=self
		nc.requestAuthorization(options: [.alert, .sound]) { granted, err in
			if !granted{
				DispatchQueue.main.async { self.showNotificationsDeniedAlert() }
			}
		}
		TransferNotificationManager.shared.registerCategories()

		NearbyConnectionManager.shared.mainAppDelegate=self
		NearbyConnectionManager.shared.onDevicesChanged={ [weak self] in
			self?.rebuildDeviceMenus()
			PopoverViewModel.shared.refreshDevices()
			DevicePickerWindowController.shared.refreshDevices()
		}
		NearbyConnectionManager.shared.onDiscoveryStateChanged={ errorMessage in
			PopoverViewModel.shared.discoveryError=errorMessage
		}
		NearbyConnectionManager.shared.onQrCodeDeviceFound={ device in
			PopoverViewModel.shared.handleQrCodeDeviceFound(device)
		}
		NearbyConnectionManager.shared.onOutgoingTransferEvent={ [weak self] deviceID, event in
			self?.handleOutgoingEvent(deviceID: deviceID, event: event)
		}
		// Reading the settings also restores the folder received files go to,
		// which has to happen before anything can be accepted.
		AppSettings.shared.applyVisibility()

		// Show live progress in the menu bar itself, and keep the transfer cards
		// in the dropdown up to date.
		TransferProgressController.shared.onStatusChanged={ [weak self] status in
			self?.statusItem?.button?.title=status.map({" \($0)"}) ?? ""
		}
		TransferProgressController.shared.onTransfersChanged={ [weak self] in
			self?.transfersDidChange()
		}
		TransferProgressController.shared.onProgressChanged={ [weak self] in
			self?.refreshTransferCards()
		}
	}

	func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
		statusItem?.isVisible=true
		return true
	}

	func applicationWillTerminate(_ aNotification: Notification) {
		UNUserNotificationCenter.current().removeAllDeliveredNotifications()
		// Withdraw our Bonjour record so we do not linger on other devices.
		NearbyConnectionManager.shared.setVisible(false)
	}

	func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
		return true
	}

	// MARK: - Menu bar

	private func buildStatusMenu(){
		let menu=NSMenu()
		menu.delegate=self

		// The app's identity at the top, so the dropdown reads as QuickShare
		// rather than a bare list of commands.
		let header=NSMenuItem()
		header.view=StatusMenuHeaderView(deviceName: Host.current().localizedName ?? "Mac")
		menu.addItem(header)

		let visible=NSMenuItem(title: "", action: #selector(toggleVisibility(_:)), keyEquivalent: "")
		visible.target=self
		menu.addItem(visible)
		visibilityMenuItem=visible

		// Live transfer cards go in here, after the separator, and are inserted
		// on demand.
		menu.addItem(NSMenuItem.separator())

		clipboardMenu=NSMenu()
		let clipboardItem=NSMenuItem(title: NSLocalizedString("SendClipboard", value: "Send Clipboard to", comment: ""), action: nil, keyEquivalent: "")
		MenuIcon.apply(clipboardItem, "doc.on.clipboard")
		clipboardItem.submenu=clipboardMenu
		menu.addItem(clipboardItem)

		let filesItem=NSMenuItem(title: NSLocalizedString("SendFiles", value: "Send Files…", comment: ""), action: #selector(sendFiles(_:)), keyEquivalent: "")
		filesItem.target=self
		MenuIcon.apply(filesItem, "paperplane")
		menu.addItem(filesItem)

		historyMenu=NSMenu()
		let historyItem=NSMenuItem(title: NSLocalizedString("History", value: "History", comment: ""), action: nil, keyEquivalent: "")
		MenuIcon.apply(historyItem, "clock.arrow.circlepath")
		historyItem.submenu=historyMenu
		menu.addItem(historyItem)

		menu.addItem(NSMenuItem.separator())

		let prefsItem=NSMenuItem(title: NSLocalizedString("Preferences", value: "Preferences…", comment: ""), action: #selector(openPreferences(_:)), keyEquivalent: ",")
		prefsItem.target=self
		MenuIcon.apply(prefsItem, "gearshape")
		menu.addItem(prefsItem)

		let receivedFolderItem=NSMenuItem(title: NSLocalizedString("OpenReceivedFiles", value: "Open Received Files Folder", comment: ""), action: #selector(openReceivedFilesFolder(_:)), keyEquivalent: "")
		receivedFolderItem.target=self
		MenuIcon.apply(receivedFolderItem, "folder")
		menu.addItem(receivedFolderItem)

		menu.addItem(NSMenuItem.separator())

		let quitItem=NSMenuItem(title: NSLocalizedString("Quit", value: "Quit QuickShare", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
		MenuIcon.apply(quitItem, "power")
		menu.addItem(quitItem)

		statusItem=NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
		let icon=NSImage(named: "MenuBarIcon")
		icon?.isTemplate=true
		statusItem?.button?.image=icon
		// Monospaced digits keep the live transfer rate from making the menu bar
		// jitter as the numbers change.
		statusItem?.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
		statusItem?.button?.toolTip="QuickShare"
		statusItem?.button?.target=self
		statusItem?.button?.action=#selector(statusItemClicked(_:))
		statusItem?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
		statusItem?.behavior = .removalAllowed
		contextMenu=menu
		setupPopover()

		updateVisibilityMenuState()
		// Every row has its icon now, so the column they put their titles in can
		// be measured from them; the cards and the header follow it.
		MenuMetrics.measure(in: menu)
	}

	private func setupPopover() {
		let p = NSPopover()
		p.behavior = .transient
		p.animates = true
		p.delegate = self
		let hosting = NSHostingController(rootView: MenuBarPopoverView())
		hosting.sizingOptions = .preferredContentSize
		p.contentViewController = hosting
		popover = p

		TransferProgressHUDController.shared.onAcceptTransfer = { [weak self] id in
			self?.acceptIncomingTransfer(id: id)
		}
		TransferProgressHUDController.shared.onDeclineTransfer = { [weak self] id in
			self?.declineIncomingTransfer(id: id)
		}
		TransferProgressHUDController.shared.onCancelTransfer = { [weak self] id in
			self?.cancelTransfer(id: id)
		}

		let vm = PopoverViewModel.shared
		vm.onAcceptTransfer = { [weak self] id in
			self?.acceptIncomingTransfer(id: id)
		}
		vm.onDeclineTransfer = { [weak self] id in
			self?.declineIncomingTransfer(id: id)
		}
		vm.onCancelTransfer = { [weak self] id in
			self?.cancelTransfer(id: id)
		}
		vm.onSendFiles = { [weak self] urls, device in
			guard let self = self, let deviceID = device.id else { return false }
			return self.startSendingFiles(urls, toDeviceID: deviceID, deviceName: device.name)
		}
		vm.onSendClipboard = { [weak self] device in
			guard let self = self, let deviceID = device.id else { return false }
			guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return false }
			let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
			let isURL = trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
			return self.startSendingText(text, isURL: isURL, toDeviceID: deviceID, deviceName: device.name)
		}
		vm.onOpenPreferences = { [weak self] in
			self?.popover?.performClose(nil)
			self?.openPreferences(nil)
		}
		vm.onQuit = {
			NSApp.terminate(nil)
		}
	}

	@objc private func statusItemClicked(_ sender: Any?) {
		guard let button = statusItem?.button else { return }
		if NSApp.currentEvent?.type == .rightMouseUp, let menu = contextMenu {
			statusItem?.menu = menu
			button.performClick(nil)
			statusItem?.menu = nil
			return
		}
		guard let popover = popover else { return }
		if popover.isShown {
			popover.performClose(sender)
		} else {
			PopoverViewModel.shared.refreshDevices()
			PopoverViewModel.shared.activeTransfers = TransferProgressController.shared.transfers
			if let view = popover.contentViewController?.view {
				view.layoutSubtreeIfNeeded()
				let fitting = view.fittingSize
				if fitting.width > 0, fitting.height > 0 {
					popover.contentSize = fitting
				}
			}
			let positioningView = button.superview ?? button
			let rectInView = positioningView.convert(button.bounds, from: button)
			let anchorRect = NSRect(
				x: rectInView.minX,
				y: positioningView.bounds.minY,
				width: rectInView.width,
				height: positioningView.bounds.height
			)
			let edge: NSRectEdge = positioningView.isFlipped ? .maxY : .minY
			popover.show(relativeTo: anchorRect, of: positioningView, preferredEdge: edge)
			ensurePopoverBelowMenuBar()
			NSApp.activate(ignoringOtherApps: true)
		}
	}

	func popoverWillShow(_ notification: Notification) {
		TransferProgressHUDController.shared.setSuppressedByPopover(true)
		NearbyConnectionManager.shared.startDeviceDiscovery()
		PopoverViewModel.shared.refreshDevices()
		startTransferRefreshTimer()
	}

	func popoverDidShow(_ notification: Notification) {
		ensurePopoverBelowMenuBar()
	}

	private func ensurePopoverBelowMenuBar() {
		guard let popoverWindow = popover?.contentViewController?.view.window,
			  let statusWindow = statusItem?.button?.window else { return }
		let menuBarBottom = statusWindow.frame.minY
		if popoverWindow.frame.maxY > menuBarBottom {
			var frame = popoverWindow.frame
			frame.origin.y = menuBarBottom - frame.height - 4
			popoverWindow.setFrame(frame, display: true)
		}
	}

	func popoverDidClose(_ notification: Notification) {
		TransferProgressHUDController.shared.setSuppressedByPopover(false)
		if !TransferProgressController.shared.hasTransfers {
			stopTransferRefreshTimer()
		}
		PopoverViewModel.shared.closeQRCode()
		NearbyConnectionManager.shared.stopDeviceDiscovery()
	}

	private func deviceSymbol(for type:RemoteDeviceInfo.DeviceType)->String{
		switch type{
		case .phone:
			return "iphone"
		case .tablet:
			return "ipad"
		case .computer:
			return "laptopcomputer"
		case .unknown:
			return "questionmark.circle"
		}
	}

	@objc private func openReceivedFilesFolder(_ sender:Any?){
		NSWorkspace.shared.open(ReceivedFiles.directory)
	}

	private func populateDeviceMenu(_ menu:NSMenu, selector:Selector){
		menu.removeAllItems()
		let devices=NearbyConnectionManager.shared.discoveredDevices
		if devices.isEmpty{
			let item=NSMenuItem(title: NSLocalizedString("NoDevices", value: "No devices found…", comment: ""), action: nil, keyEquivalent: "")
			MenuIcon.apply(item, "magnifyingglass")
			item.isEnabled=false
			menu.addItem(item)
			return
		}
		for device in devices{
			let item=NSMenuItem(title: device.name, action: selector, keyEquivalent: "")
			item.representedObject=device.id
			item.target=self
			// The icon says what kind of device it is at a glance, which matters
			// when a phone and a tablet share a name.
			MenuIcon.apply(item, deviceSymbol(for: device.type))
			menu.addItem(item)
		}
	}

	private func rebuildDeviceMenus(){
		guard let clipboardMenu=clipboardMenu else {return}
		populateDeviceMenu(clipboardMenu, selector: #selector(sendClipboardToDevice(_:)))
	}

	func menuWillOpen(_ menu: NSMenu) {
		statusMenuIsOpen=true
		NearbyConnectionManager.shared.startDeviceDiscovery()
		rebuildDeviceMenus()
		rebuildTransferSection()
		rebuildHistoryMenu()
		updateVisibilityMenuState()
		startTransferRefreshTimer()
	}

	func menuDidClose(_ menu: NSMenu) {
		statusMenuIsOpen=false
		if !TransferProgressController.shared.hasTransfers {
			stopTransferRefreshTimer()
		}
		NearbyConnectionManager.shared.stopDeviceDiscovery()
	}

	// MARK: - Live transfer cards in the menu

	/// Inserts one card per in-flight transfer directly into the status menu, so
	/// the dropdown is where progress shows up.
	///
	/// Only called while the menu is closed: adding and removing items underneath
	/// an open menu makes it jump around.
	private func rebuildTransferSection(){
		guard let menu=statusItem?.menu else {return}
		for item in transferItems{
			menu.removeItem(item)
		}
		transferItems.removeAll()
		transferCards.removeAll()

		let displays=TransferProgressController.shared.transfers
		guard !displays.isEmpty else {return}

		var index=transferSectionIndex
		for display in displays{
			let (item, card)=TransferCard.menuItem(for: display) { [weak self] in
				guard let self=self else {return}
				// Close the menu first, so dropping the card is a closed-menu
				// change rather than one that shifts the open menu.
				menu.cancelTracking()
				self.menuDidClose(menu)
				self.cancelTransfer(id: display.id)
			}
			card.update(display)
			menu.insertItem(item, at: index)
			index+=1
			transferItems.append(item)
			transferCards[display.id]=card
		}
		let separator=NSMenuItem.separator()
		menu.insertItem(separator, at: index)
		transferItems.append(separator)
	}

	/// Redraws the cards that are already on screen, without touching the menu
	/// structure.
	private func refreshTransferCards(){
		let transfers = TransferProgressController.shared.transfers
		PopoverViewModel.shared.activeTransfers = transfers
		TransferProgressHUDController.shared.update(transfers: transfers)
		for display in transfers{
			transferCards[display.id]?.update(display)
		}
	}

	private func transfersDidChange(){
		let transfers = TransferProgressController.shared.transfers
		PopoverViewModel.shared.activeTransfers = transfers
		TransferProgressHUDController.shared.update(transfers: transfers)
		if TransferProgressController.shared.hasTransfers {
			startTransferRefreshTimer()
		} else if !statusMenuIsOpen && popover?.isShown != true {
			stopTransferRefreshTimer()
		}
		if statusMenuIsOpen{
			refreshTransferCards()
		}else{
			rebuildTransferSection()
		}
	}

	private func acceptIncomingTransfer(id: String) {
		TransferNotificationManager.shared.clearTransferNotification(id: id, direction: .receiving)
		PopoverViewModel.shared.pendingIncoming.removeAll { $0.id == id }
		TransferProgressHUDController.shared.updatePending(PopoverViewModel.shared.pendingIncoming)
		NearbyConnectionManager.shared.submitUserConsent(transferID: id, accept: true)
	}

	private func declineIncomingTransfer(id: String) {
		NearbyConnectionManager.shared.submitUserConsent(transferID: id, accept: false)
		activeIncomingTransfers.removeValue(forKey: id)
		PopoverViewModel.shared.pendingIncoming.removeAll { $0.id == id }
		TransferProgressHUDController.shared.updatePending(PopoverViewModel.shared.pendingIncoming)
		TransferNotificationManager.shared.clearTransferNotification(id: id, direction: .receiving)
	}

	private func cancelTransfer(id: String) {
		let direction = TransferProgressController.shared.direction(for: id)
			?? (activeIncomingTransfers[id] != nil ? .receiving : .sending)
		switch direction {
		case .receiving:
			NearbyConnectionManager.shared.cancelIncomingTransfer(id: id)
		case .sending:
			NearbyConnectionManager.shared.cancelOutgoingTransfer(id: id)
		}
	}

	private func startTransferRefreshTimer(){
		guard transferRefreshTimer==nil else {return}
		// While the menu is open the rates keep decaying and the time estimates
		// keep counting down, so refresh them on screen.
		let timer=Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
			guard let self=self else {return}
			TransferProgressController.shared.refreshRates()
			self.refreshTransferCards()
		}
		RunLoop.main.add(timer, forMode: .common)
		transferRefreshTimer=timer
	}

	private func stopTransferRefreshTimer(){
		transferRefreshTimer?.invalidate()
		transferRefreshTimer=nil
	}

	// MARK: - Sending from this Mac

	@objc private func sendClipboardToDevice(_ sender:NSMenuItem){
		guard let deviceID=sender.representedObject as? String else {return}
		let pasteboard=NSPasteboard.general
		guard let text=pasteboard.string(forType: .string), !text.isEmpty else{
			showAlert(title: NSLocalizedString("ClipboardEmpty.Title", value: "Nothing to send", comment: ""), message: NSLocalizedString("ClipboardEmpty.Message", value: "The clipboard does not contain any text.", comment: ""))
			return
		}
		let trimmed=text.trimmingCharacters(in: .whitespacesAndNewlines)
		let isURL=trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
		guard startSendingText(text, isURL: isURL, toDeviceID: deviceID, deviceName: deviceName(forID: deviceID)) else{
			showAlert(title: NSLocalizedString("DeviceGone.Title", value: "Device unavailable", comment: ""), message: NSLocalizedString("DeviceGone.Message", value: "That device is no longer reachable. Make sure Quick Share is open on it and try again.", comment: ""))
			return
		}
	}

	@discardableResult
	private func startSendingText(_ text: String, isURL: Bool, toDeviceID deviceID: String, deviceName: String) -> Bool {
		guard NearbyConnectionManager.shared.sendText(text, isURL: isURL, toDeviceID: deviceID) else {
			return false
		}
		pendingOutgoing[deviceID] = PendingOutgoing(
			kind: isURL ? .sentLink : .sentText,
			title: isURL ? linkSummary(text) : textPreview(text),
			payload: text,
			deviceName: deviceName
		)
		return true
	}

	@discardableResult
	private func startSendingFiles(_ urls: [URL], toDeviceID deviceID: String, deviceName: String) -> Bool {
		guard NearbyConnectionManager.shared.startOutgoingTransfer(deviceID: deviceID, delegate: nil, urls: urls) else {
			return false
		}
		let title: String
		if urls.count == 1 {
			title = urls[0].lastPathComponent
		} else {
			title = String(format: NSLocalizedString("History.NFiles", value: "%d files", comment: ""), urls.count)
		}
		pendingOutgoing[deviceID] = PendingOutgoing(
			kind: .sentFile,
			title: title,
			payload: urls.map({ $0.path }).joined(separator: "\n"),
			deviceName: deviceName
		)
		return true
	}

	@objc private func sendFiles(_ sender:Any?){
		let panel=NSOpenPanel()
		panel.canChooseFiles=true
		panel.canChooseDirectories=false
		panel.allowsMultipleSelection=true
		panel.prompt=NSLocalizedString("ChooseDevice", value: "Choose Device…", comment: "")
		NSApp.activate(ignoringOtherApps: true)
		panel.begin { [weak self] response in
			guard response == .OK, !panel.urls.isEmpty else {return}
			let urls=panel.urls
			DevicePickerWindowController.shared.show(for: urls) { [weak self] deviceID in
				guard let self = self else { return }
				guard self.startSendingFiles(urls, toDeviceID: deviceID, deviceName: self.deviceName(forID: deviceID)) else{
					self.showAlert(title: NSLocalizedString("DeviceGone.Title", value: "Device unavailable", comment: ""), message: NSLocalizedString("DeviceGone.Message", value: "That device is no longer reachable. Make sure Quick Share is open on it and try again.", comment: ""))
					return
				}
			}
		}
	}

	@objc private func openPreferences(_ sender:Any?){
		PreferencesWindowController.shared.show()
	}

	@objc private func toggleVisibility(_ sender:Any?){
		AppSettings.shared.visible.toggle()
		updateVisibilityMenuState()
	}

	private func updateVisibilityMenuState(){
		let visible=AppSettings.shared.visible
		// The eye carries the state instead of a checkmark: with an icon on the
		// row anyway, a tick would just be a second, redundant mark.
		if let item=visibilityMenuItem{
			MenuIcon.apply(item, visible ? "eye" : "eye.slash")
		}
		visibilityMenuItem?.title = visible
			? NSLocalizedString("VisibleToEveryone", value: "Visible to everyone on this network", comment: "")
			: NSLocalizedString("HiddenFromOthers", value: "Hidden from other devices", comment: "")
	}

	// MARK: - Outgoing transfer events

	private func handleOutgoingEvent(deviceID:String, event:OutgoingTransferEvent){
		switch event{
		case .finished:
			TransferProgressController.shared.finish(id: deviceID)
			let pending=pendingOutgoing.removeValue(forKey: deviceID)
			if let pending=pending{
				HistoryStore.shared.record(kind: pending.kind, title: pending.title, payload: pending.payload, deviceName: pending.deviceName)
				rebuildHistoryMenu()
			}
			TransferNotificationManager.shared.postSent(
				id: deviceID,
				deviceName: pending?.deviceName ?? deviceName(forID: deviceID),
				summary: pending?.title ?? "",
				isClipboard: pending?.kind.isFile == false)
		case .failed(let error):
			TransferProgressController.shared.finish(id: deviceID)
			let pending=pendingOutgoing.removeValue(forKey: deviceID)
			TransferNotificationManager.shared.postFailure(
				id: deviceID,
				direction: .sending,
				deviceName: pending?.deviceName ?? deviceName(forID: deviceID),
				message: errorMessage(for: error))
		case .progress(let progress):
			guard let pending=pendingOutgoing[deviceID], pending.kind.isFile else {break}
			TransferProgressController.shared.update(
				id: deviceID,
				deviceName: pending.deviceName,
				direction: .sending,
				progress: progress)
		case .established, .accepted:
			break
		}
	}

	// MARK: - MainAppDelegate (receiving)

	func obtainUserConsent(for transfer: TransferMetadata, from device: RemoteDeviceInfo) {
		let isFavourite=FavouritesStore.shared.isFavourite(device.name)
		// Remember the transfer whichever way consent goes: the progress and
		// completion callbacks are keyed by this id.
		activeIncomingTransfers[transfer.id]=TransferInfo(device: device, transfer: transfer, isSilentFavourite: isFavourite)
		// Favourite devices are trusted: accept silently, with no notification.
		if isFavourite{
			NearbyConnectionManager.shared.submitUserConsent(transferID: transfer.id, accept: true)
			return
		}
		if AppSettings.shared.autoAccept{
			NearbyConnectionManager.shared.submitUserConsent(transferID: transfer.id, accept: true)
			return
		}

		let description = TransferNotificationManager.shared.consentDescription(for: transfer, from: device)
		let pending = PendingTransferInfo(
			id: transfer.id,
			deviceName: device.name,
			description: description,
			deviceID: transfer.id
		)
		PopoverViewModel.shared.pendingIncoming.append(pending)
		TransferProgressHUDController.shared.updatePending(PopoverViewModel.shared.pendingIncoming)
		NSSound(named: "Glass")?.play()
	}

	func incomingTransfer(id: String, didFinishWith error: Error?) {
		TransferProgressController.shared.finish(id: id)
		if PopoverViewModel.shared.pendingIncoming.contains(where: { $0.id == id }) {
			PopoverViewModel.shared.pendingIncoming.removeAll { $0.id == id }
			TransferProgressHUDController.shared.updatePending(PopoverViewModel.shared.pendingIncoming)
		}
		guard let transfer=activeIncomingTransfers.removeValue(forKey: id) else {return}
		if let error=error{
			TransferNotificationManager.shared.postFailure(
				id: id,
				direction: .receiving,
				deviceName: transfer.device.name,
				message: errorMessage(for: error))
		} else if !transfer.receivedFileURLs.isEmpty {
			TransferNotificationManager.shared.postReceivedFiles(
				id: id,
				deviceName: transfer.device.name,
				fileURLs: transfer.receivedFileURLs)
		} else {
			TransferNotificationManager.shared.clearTransferNotification(id: id, direction: .receiving)
		}
	}

	func incomingTransfer(id: String, didProgressWith progress: TransferProgress) {
		guard let info=activeIncomingTransfers[id] else {return}
		TransferProgressController.shared.update(
			id: id,
			deviceName: info.device.name,
			direction: .receiving,
			progress: progress)
	}

	func incomingText(_ text: String, isURL: Bool, from device: RemoteDeviceInfo?) {
		lastTextReceivedFrom=device
		let deviceName=device?.name ?? unknownDeviceName
		if isURL{
			TransferNotificationManager.shared.postInfo(
				title: NSLocalizedString("LinkReceived.Title", value: "Link opened", comment: ""),
				body: text,
				linkURL: text)
			HistoryStore.shared.record(kind: .receivedLink, title: linkSummary(text), payload: text, deviceName: deviceName)
		}else{
			let preview=textPreview(text)
			TransferNotificationManager.shared.postInfo(
				title: NSLocalizedString("TextReceived.Title", value: "Text copied to clipboard", comment: ""),
				body: preview)
			HistoryStore.shared.record(kind: .receivedText, title: preview, payload: text, deviceName: deviceName)
		}
		rebuildHistoryMenu()
	}

	func incomingFile(at url: URL, transferID: String, from device: RemoteDeviceInfo?) {
		if activeIncomingTransfers[transferID] != nil {
			activeIncomingTransfers[transferID]?.receivedFileURLs.append(url)
		} else {
			TransferNotificationManager.shared.postReceivedFiles(
				id: transferID,
				deviceName: device?.name ?? unknownDeviceName,
				fileURLs: [url])
		}
		HistoryStore.shared.record(kind: .receivedFile, title: url.lastPathComponent, payload: url.path, deviceName: device?.name ?? unknownDeviceName)
		rebuildHistoryMenu()
	}

	// MARK: - History menu

	private func rebuildHistoryMenu(){
		guard let historyMenu=historyMenu else {return}
		historyMenu.removeAllItems()
		let items=HistoryStore.shared.items
		if items.isEmpty{
			let empty=NSMenuItem(title: NSLocalizedString("History.Empty", value: "No recent transfers", comment: ""), action: nil, keyEquivalent: "")
			MenuIcon.apply(empty, "clock")
			empty.isEnabled=false
			historyMenu.addItem(empty)
			return
		}
		for item in items{
			let menuItem=NSMenuItem(title: historyMenuTitle(for: item), action: #selector(historyItemSelected(_:)), keyEquivalent: "")
			menuItem.representedObject=item.id.uuidString
			menuItem.target=self
			menuItem.toolTip=historyTooltip(for: item)
			MenuIcon.apply(menuItem, historySymbol(for: item.kind))
			historyMenu.addItem(menuItem)
		}
		historyMenu.addItem(NSMenuItem.separator())
		let clear=NSMenuItem(title: NSLocalizedString("History.Clear", value: "Clear History", comment: ""), action: #selector(clearHistory(_:)), keyEquivalent: "")
		clear.target=self
		MenuIcon.apply(clear, "trash")
		historyMenu.addItem(clear)
	}

	@objc private func historyItemSelected(_ sender:NSMenuItem){
		guard let idString=sender.representedObject as? String,
		      let uuid=UUID(uuidString: idString),
		      let item=HistoryStore.shared.items.first(where: {$0.id==uuid}) else {return}
		switch item.kind{
		case .receivedText, .sentText:
			guard let text=item.payload else {return}
			let pasteboard=NSPasteboard.general
			pasteboard.clearContents()
			pasteboard.setString(text, forType: .string)
			postInfoNotification(title: NSLocalizedString("History.Copied", value: "Copied to clipboard", comment: ""), body: textPreview(text))
		case .receivedLink, .sentLink:
			guard let text=item.payload, let url=URL(string: text) else {return}
			NSWorkspace.shared.open(url)
		case .receivedFile, .sentFile:
			revealInFinder(item.payload)
		}
	}

	@objc private func clearHistory(_ sender:Any?){
		HistoryStore.shared.clear()
		rebuildHistoryMenu()
	}

	private func revealInFinder(_ payload:String?){
		guard let payload=payload else {return}
		let urls=payload.split(separator: "\n").map({URL(fileURLWithPath: String($0))})
			.filter({FileManager.default.fileExists(atPath: $0.path)})
		guard !urls.isEmpty else{
			showAlert(title: NSLocalizedString("History.FileGone.Title", value: "File not found", comment: ""), message: NSLocalizedString("History.FileGone.Message", value: "The file is no longer at its original location.", comment: ""))
			return
		}
		NSWorkspace.shared.activateFileViewerSelecting(urls)
	}

	private func historyMenuTitle(for item:HistoryItem)->String{
		let direction=item.kind.outgoing
			? NSLocalizedString("History.Sent", value: "Sent", comment: "")
			: NSLocalizedString("History.Received", value: "Received", comment: "")
		let what:String
		switch item.kind{
		case .receivedText, .sentText:
			what=String(format: NSLocalizedString("History.Text", value: "text “%@”", comment: ""), item.title)
		case .receivedLink, .sentLink:
			what=String(format: NSLocalizedString("History.Link", value: "link %@", comment: ""), item.title)
		case .receivedFile, .sentFile:
			what=item.title
		}
		let title="\(direction) \(what) — \(item.deviceName)"
		return title.count>90 ? String(title.prefix(90))+"…" : title
	}

	private func historyTooltip(for item:HistoryItem)->String{
		let timestamp=AppDelegate.historyDateFormatter.string(from: item.date)
		guard let payload=item.payload, !item.kind.isFile else{
			return "\(item.deviceName) · \(timestamp)"
		}
		return "\(payload)\n\n\(item.deviceName) · \(timestamp)"
	}

	private func historySymbol(for kind:HistoryKind)->String{
		switch kind{
		case .receivedText, .sentText: return "doc.on.clipboard"
		case .receivedLink, .sentLink: return "link"
		case .receivedFile, .sentFile: return "doc"
		}
	}

	// MARK: - Small helpers

	private var unknownDeviceName:String{
		NSLocalizedString("UnknownDevice", value: "Unknown device", comment: "")
	}

	private func deviceName(forID deviceID:String)->String{
		NearbyConnectionManager.shared.deviceName(forID: deviceID) ?? unknownDeviceName
	}

	private func textPreview(_ text:String)->String{
		let flattened=text.replacingOccurrences(of: "\n", with: " ")
		return flattened.count>140 ? String(flattened.prefix(140))+"…" : flattened
	}

	private func linkSummary(_ text:String)->String{
		guard let url=URL(string: text), let host=url.host else{
			return textPreview(text)
		}
		return host
	}

	private static let historyDateFormatter:DateFormatter={
		let formatter=DateFormatter()
		formatter.dateStyle = .short
		formatter.timeStyle = .short
		return formatter
	}()

	// MARK: - Notifications

	func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
		completionHandler([.banner, .sound])
	}

	func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
		TransferNotificationManager.shared.handleResponse(
			response,
			onIncomingConsent: { [weak self] transferID, accepted in
				DispatchQueue.main.async {
					if accepted {
						self?.acceptIncomingTransfer(id: transferID)
					} else {
						self?.declineIncomingTransfer(id: transferID)
					}
				}
			},
			completionHandler: completionHandler)
	}

	private func postInfoNotification(title:String, body:String){
		TransferNotificationManager.shared.postInfo(title: title, body: body)
	}

	private func postErrorNotification(_ message:String, title:String?=nil){
		TransferNotificationManager.shared.postInfo(title: title ?? NSLocalizedString("Error.Title", value: "QuickShare", comment: ""), body: message)
	}

	private func errorMessage(for error:Error)->String{
		if let ne=(error as? NearbyError){
			switch ne{
			case .inputOutput:
				return NSLocalizedString("Error.IO", value: "Disk I/O error", comment: "")
			case .protocolError, .requiredFieldMissing:
				return NSLocalizedString("Error.Protocol", value: "Communication error", comment: "")
			case .ukey2:
				return NSLocalizedString("Error.Crypto", value: "Encryption error", comment: "")
			case .canceled(let reason):
				switch reason{
				case .userRejected: return NSLocalizedString("TransferDeclined", value: "Declined", comment: "")
				case .userCanceled: return NSLocalizedString("TransferCanceled", value: "Canceled", comment: "")
				case .notEnoughSpace: return NSLocalizedString("NotEnoughSpace", value: "Not enough disk space", comment: "")
				case .unsupportedType: return NSLocalizedString("UnsupportedType", value: "Attachment type not supported", comment: "")
				case .timedOut: return NSLocalizedString("TransferTimedOut", value: "Timed out", comment: "")
				}
			}
		}
		return error.localizedDescription
	}

	private func showAlert(title:String, message:String){
		DispatchQueue.main.async {
			let alert=NSAlert()
			alert.messageText=title
			alert.informativeText=message
			alert.addButton(withTitle:"OK")
			alert.runModal()
		}
	}

	private func showNotificationsDeniedAlert(){
		let alert=NSAlert()
		alert.alertStyle = .critical
		alert.messageText=NSLocalizedString("NotificationsDenied.Title", value: "Notification Permission Required", comment: "")
		alert.informativeText=NSLocalizedString("NotificationsDenied.Message", value: "QuickShare needs to display notifications so you can accept incoming transfers. Please allow notifications in System Settings.", comment: "")
		alert.addButton(withTitle: NSLocalizedString("NotificationsDenied.OpenSettings", value: "Open settings", comment: ""))
		alert.addButton(withTitle: NSLocalizedString("Quit", value: "Quit QuickShare", comment: ""))
		let result=alert.runModal()
		if result==NSApplication.ModalResponse.alertFirstButtonReturn{
			NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!)
		}else if result==NSApplication.ModalResponse.alertSecondButtonReturn{
			NSApplication.shared.terminate(nil)
		}
	}
}

// MARK: - Menu header

/// The top of the dropdown: the app's identity, so the menu reads as QuickShare
/// rather than a bare list of commands.
final class StatusMenuHeaderView:NSView{
	/// The width the panel has settled on, so the header does not make the menu
	/// change width as transfers come and go.
	static let width:CGFloat=MenuMetrics.panelWidth

	private static let height:CGFloat=48
	/// Small enough to sit in the space left of the title column, so the app
	/// name lines up with the rows underneath.
	private static let iconSize:CGFloat=22

	override var isFlipped:Bool{
		return true
	}

	init(deviceName:String){
		super.init(frame: NSRect(x: 0, y: 0, width: StatusMenuHeaderView.width, height: StatusMenuHeaderView.height))

		let size=StatusMenuHeaderView.iconSize
		let icon=NSImageView()
		icon.image=NSImage(named: "AppIcon") ?? NSApp.applicationIconImage
		icon.imageScaling = .scaleProportionallyUpOrDown
		// Centred on the column the menu puts its own row icons in.
		icon.frame=NSRect(x: max(0, MenuMetrics.textInset-size-4), y: (StatusMenuHeaderView.height-size)/2,
		                  width: size, height: size)
		addSubview(icon)

		let textX=MenuMetrics.textInset
		let textWidth=max(0, StatusMenuHeaderView.width-textX-MenuMetrics.textInset)

		let title=NSTextField(labelWithString: "QuickShare")
		title.font = .systemFont(ofSize: 13, weight: .semibold)
		title.lineBreakMode = .byTruncatingTail
		title.frame=NSRect(x: textX, y: 10, width: textWidth, height: 16)
		addSubview(title)

		let subtitle=NSTextField(labelWithString: deviceName)
		subtitle.font = .systemFont(ofSize: 11)
		subtitle.textColor = .secondaryLabelColor
		subtitle.lineBreakMode = .byTruncatingTail
		subtitle.frame=NSRect(x: textX, y: 26, width: textWidth, height: 14)
		addSubview(subtitle)
	}

	required init?(coder:NSCoder){
		fatalError("not supported")
	}
}

struct TransferInfo{
	let device:RemoteDeviceInfo
	let transfer:TransferMetadata
	var receivedFileURLs:[URL]=[]
	var isSilentFavourite:Bool=false
}

/// Details of an outgoing transfer, remembered until the matching completion
/// event arrives so a history entry can be recorded with the right metadata.
struct PendingOutgoing{
	let kind:HistoryKind
	let title:String
	let payload:String?
	let deviceName:String
}

// MARK: - Device picker for file-first sending

private final class DevicePickerStore: ObservableObject {
	@Published var devices: [RemoteDeviceInfo]=[]
	@Published var fileSummary: String=""
}

private struct DevicePickerView: View {
	@ObservedObject var store: DevicePickerStore
	let onSelect: (String) -> Void
	let onCancel: () -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			VStack(alignment: .leading, spacing: 2) {
				Text(NSLocalizedString("DevicePicker.Title", value: "Send to Device", comment: ""))
					.font(.headline)
				Text(store.fileSummary)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}

			if store.devices.isEmpty {
				ContentUnavailableView(
					NSLocalizedString("DevicePicker.Searching", value: "Looking for devices…", comment: ""),
					systemImage: "antenna.radiowaves.left.and.right",
					description: Text(NSLocalizedString("DevicePicker.Hint", value: "Make sure Quick Share is open on the receiving device.", comment: ""))
				)
				.frame(maxWidth: .infinity, minHeight: 160)
			} else {
				ScrollView {
					VStack(spacing: 6) {
						ForEach(store.devices, id: \.id) { device in
							Button {
								if let id=device.id {
									onSelect(id)
								}
							} label: {
								HStack(spacing: 10) {
									Image(systemName: symbolName(for: device.type))
										.frame(width: 20)
									Text(device.name)
										.frame(maxWidth: .infinity, alignment: .leading)
									Image(systemName: "chevron.right")
										.font(.caption)
										.foregroundStyle(.secondary)
								}
								.padding(.horizontal, 12)
								.padding(.vertical, 8)
							}
							.buttonStyle(.glass)
						}
					}
				}
				.frame(minHeight: 160, maxHeight: 240)
			}

			HStack {
				Spacer()
				Button(NSLocalizedString("Cancel", value: "Cancel", comment: ""), action: onCancel)
					.keyboardShortcut(.cancelAction)
			}
		}
		.padding(16)
		.frame(width: 340)
	}

	private func symbolName(for type: RemoteDeviceInfo.DeviceType) -> String {
		switch type {
		case .phone: return "iphone"
		case .tablet: return "ipad"
		case .computer: return "laptopcomputer"
		default: return "tv"
		}
	}
}

final class DevicePickerWindowController: NSObject, NSWindowDelegate {
	static let shared=DevicePickerWindowController()

	private var window: NSWindow?
	private let store=DevicePickerStore()
	private var onSelectHandler: ((String) -> Void)?

	func show(for urls: [URL], onSelect: @escaping (String) -> Void) {
		onSelectHandler=onSelect
		if urls.count==1 {
			store.fileSummary=urls[0].lastPathComponent
		} else {
			store.fileSummary=String(format: NSLocalizedString("History.NFiles", value: "%d files", comment: ""), urls.count)
		}
		refreshDevices()
		NearbyConnectionManager.shared.startDeviceDiscovery()

		if window==nil {
			let view=DevicePickerView(
				store: store,
				onSelect: { [weak self] deviceID in
					self?.select(deviceID)
				},
				onCancel: { [weak self] in
					self?.close()
				}
			)
			let hosting=NSHostingController(rootView: view)
			let win=NSWindow(contentViewController: hosting)
			win.title=NSLocalizedString("DevicePicker.WindowTitle", value: "Send Files", comment: "")
			win.styleMask=[.titled, .closable]
			win.isReleasedWhenClosed=false
			win.delegate=self
			win.center()
			window=win
		}

		window?.makeKeyAndOrderFront(nil)
		NSApp.activate(ignoringOtherApps: true)
	}

	func refreshDevices() {
		store.devices=NearbyConnectionManager.shared.discoveredDevices
	}

	private func select(_ deviceID: String) {
		let handler=onSelectHandler
		close()
		handler?(deviceID)
	}

	private func close() {
		window?.close()
	}

	func windowWillClose(_ notification: Notification) {
		onSelectHandler=nil
		NearbyConnectionManager.shared.stopDeviceDiscovery()
	}
}
