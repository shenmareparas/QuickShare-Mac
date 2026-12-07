//
//  MenuBarPopoverView.swift
//  QuickShare
//
//  Modern Liquid Glass menu bar popover with live transfers, drag-and-drop,
//  one-click device sending, and recent transfer history.
//

import SwiftUI
import UniformTypeIdentifiers
import QuickShareKit

struct MenuBarPopoverView: View {
	@ObservedObject var viewModel = PopoverViewModel.shared
	@ObservedObject var settings = AppSettings.shared
	@ObservedObject var history = HistoryStore.shared
	@ObservedObject var favourites = FavouritesStore.shared
	@Namespace private var tabNamespace

	var body: some View {
		VStack(spacing: 0) {
			headerBar

			if let banner = viewModel.statusBanner {
				Text(banner)
					.font(.caption)
					.foregroundStyle(.secondary)
					.padding(.horizontal, 14)
					.padding(.vertical, 6)
					.frame(maxWidth: .infinity, alignment: .leading)
					.background(.quaternary.opacity(0.4))
			}

			if !viewModel.pendingIncoming.isEmpty {
				pendingSection
					.padding(.horizontal, 12)
					.padding(.top, 10)
			}

			if !viewModel.activeTransfers.isEmpty {
				activeTransfersSection
					.padding(.horizontal, 12)
					.padding(.top, 10)
			}

			popoverTabBar
				.padding(.top, 10)
				.padding(.bottom, 8)

			Divider()

			ScrollView {
				if viewModel.selectedTab == .send {
					sendTabContent
				} else {
					historyTabContent
				}
			}
			.frame(height: 260)
			.animation(nil, value: viewModel.selectedTab)

			Divider()

			footerBar
		}
		.frame(width: 360)
		.onDrop(of: [.fileURL], isTargeted: $viewModel.isDropTargeted) { providers in
			handleDrop(providers: providers)
		}
	}

	private var popoverTabBar: some View {
		GlassEffectContainer(spacing: 4) {
			HStack(spacing: 4) {
				ForEach(PopoverTab.allCases) { tab in
					let isSelected = viewModel.selectedTab == tab
					Button {
						withAnimation(.snappy(duration: 0.25)) {
							viewModel.selectedTab = tab
						}
					} label: {
						Image(systemName: tab == .send ? "paperplane" : "clock.arrow.circlepath")
							.font(.system(size: 13, weight: isSelected ? .semibold : .medium))
							.foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
							.frame(width: 52, height: 28)
							.background {
								if isSelected {
									Capsule()
										.fill(.primary.opacity(0.18))
										.glassEffect(.regular, in: .capsule)
										.matchedGeometryEffect(id: "popoverActiveTab", in: tabNamespace)
								}
							}
							.contentShape(Capsule())
					}
					.buttonStyle(.plain)
					.focusEffectDisabled()
					.help(tab.rawValue)
					.accessibilityLabel(tab.rawValue)
				}
			}
			.padding(4)
			.glassEffect(.regular, in: .capsule)
			.gesture(
				DragGesture(minimumDistance: 4)
					.onChanged { value in
						let tabs = PopoverTab.allCases
						let index = min(max(Int(value.location.x / 56), 0), tabs.count - 1)
						if viewModel.selectedTab != tabs[index] {
							withAnimation(.snappy(duration: 0.25)) {
								viewModel.selectedTab = tabs[index]
							}
						}
					}
			)
		}
	}

	private var headerBar: some View {
		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 2) {
				Text("QuickShare")
					.font(.headline)
				Text(Host.current().localizedName ?? "Mac")
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}

			Spacer()

			Button {
				settings.visible.toggle()
			} label: {
				Label(
					settings.visible ? "Visible" : "Hidden",
					systemImage: settings.visible ? "eye" : "eye.slash"
				)
				.font(.subheadline.weight(.medium))
				.contentTransition(.symbolEffect(.replace))
			}
			.buttonStyle(.glass)
			.controlSize(.regular)
			.focusEffectDisabled()
			.help(settings.visible ? "Visible to nearby devices" : "Hidden from nearby devices")

			Button {
				viewModel.onOpenPreferences?()
			} label: {
				Image(systemName: "gearshape")
			}
			.buttonStyle(.glass)
			.controlSize(.regular)
			.focusEffectDisabled()
			.help("Preferences")
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 12)
	}

	private var pendingSection: some View {
		VStack(spacing: 8) {
			ForEach(viewModel.pendingIncoming) { pending in
				VStack(alignment: .leading, spacing: 8) {
					HStack(spacing: 8) {
						Image(systemName: "arrow.down.circle.fill")
							.foregroundStyle(.tint)
							.font(.title3)
						VStack(alignment: .leading, spacing: 2) {
							Text("Incoming from \(pending.deviceName)")
								.font(.subheadline.weight(.semibold))
							Text(pending.description)
								.font(.caption)
								.foregroundStyle(.secondary)
								.lineLimit(2)
						}
						Spacer()
					}
					HStack(spacing: 8) {
						Button("Decline") {
							viewModel.onDeclineTransfer?(pending.id)
						}
						.buttonStyle(.glass)
						.controlSize(.small)

						Button("Accept") {
							viewModel.onAcceptTransfer?(pending.id)
						}
						.buttonStyle(.glassProminent)
						.controlSize(.small)
					}
					.frame(maxWidth: .infinity, alignment: .trailing)
				}
				.padding(10)
				.glassEffect(.regular, in: .rect(cornerRadius: 12))
			}
		}
	}

	private var activeTransfersSection: some View {
		VStack(spacing: 8) {
			ForEach(viewModel.activeTransfers, id: \.id) { transfer in
				VStack(alignment: .leading, spacing: 6) {
					HStack {
						Text(transfer.heading)
							.font(.subheadline.weight(.semibold))
							.lineLimit(1)
						Spacer()
						Text(transfer.percentText)
							.font(.caption.monospacedDigit())
							.foregroundStyle(.secondary)
					}

					ProgressView(value: transfer.fraction)
						.progressViewStyle(.linear)

					HStack {
						Text(transfer.rateText ?? transfer.detail)
							.font(.caption)
							.foregroundStyle(.secondary)
							.lineLimit(1)
						Spacer()
						Button("Cancel") {
							viewModel.onCancelTransfer?(transfer.id)
						}
						.buttonStyle(.borderless)
						.font(.caption)
						.foregroundStyle(.red)
					}
				}
				.padding(10)
				.glassEffect(.regular, in: .rect(cornerRadius: 12))
			}
		}
	}

	private var sendTabContent: some View {
		VStack(spacing: 12) {
			dropZoneCard

			VStack(alignment: .leading, spacing: 8) {
				HStack {
					Text("Nearby Devices")
						.font(.caption.weight(.semibold))
						.foregroundStyle(.secondary)
					Spacer()
					if !viewModel.discoveredDevices.isEmpty {
						ProgressView()
							.controlSize(.mini)
					}
				}

				if viewModel.discoveredDevices.isEmpty {
					VStack(spacing: 6) {
						Image(systemName: "antenna.radiowaves.left.and.right")
							.font(.title2)
							.foregroundStyle(.secondary)
						Text("Scanning for Devices")
							.font(.subheadline.weight(.medium))
						Text("Make sure Quick Share is open and visible on your nearby Android or Mac device.")
							.font(.caption)
							.foregroundStyle(.secondary)
							.multilineTextAlignment(.center)
							.fixedSize(horizontal: false, vertical: true)
					}
					.frame(maxWidth: .infinity)
					.padding(.vertical, 18)
					.padding(.horizontal, 12)
				} else {
					ForEach(viewModel.discoveredDevices, id: \.id) { device in
						deviceRow(device)
					}
				}
			}
		}
		.padding(12)
	}

	private var dropZoneCard: some View {
		VStack(spacing: 8) {
			if viewModel.stagedFileURLs.isEmpty {
				HStack(spacing: 10) {
					Image(systemName: viewModel.isDropTargeted ? "arrow.down.doc.fill" : "doc.badge.plus")
						.font(.title2)
						.foregroundStyle(viewModel.isDropTargeted ? Color.accentColor : .secondary)
					VStack(alignment: .leading, spacing: 2) {
						Text(viewModel.isDropTargeted ? "Drop files to stage" : "Drop files here to send")
							.font(.subheadline.weight(.medium))
						Text("Or pick files to send to a nearby device")
							.font(.caption)
							.foregroundStyle(.secondary)
					}
					Spacer()
					Button("Choose…") {
						viewModel.openFilePicker()
					}
					.buttonStyle(.glass)
					.controlSize(.small)
					.focusEffectDisabled()
				}
			} else {
				VStack(spacing: 8) {
					HStack(spacing: 10) {
						Image(systemName: viewModel.stagedFileURLs.count > 1 ? "doc.on.doc.fill" : "doc.fill")
							.font(.title3)
							.foregroundStyle(.tint)
						VStack(alignment: .leading, spacing: 2) {
							Text(viewModel.stagedFileURLs.count == 1
								? viewModel.stagedFileURLs[0].lastPathComponent
								: "\(viewModel.stagedFileURLs.count) files ready to send")
								.font(.subheadline.weight(.medium))
								.lineLimit(1)
							Text(stagedSummarySubtitle)
								.font(.caption)
								.foregroundStyle(.secondary)
						}
						Spacer()
						Button("Clear") {
							withAnimation(.snappy(duration: 0.2)) {
								viewModel.clearStagedFiles()
							}
						}
						.buttonStyle(.borderless)
						.font(.caption)
					}

					if viewModel.stagedFileURLs.count > 1 {
						ScrollView {
							VStack(spacing: 4) {
								ForEach(viewModel.stagedFileURLs, id: \.self) { url in
									HStack(spacing: 6) {
										Image(systemName: "doc")
											.font(.caption2)
											.foregroundStyle(.secondary)
										Text(url.lastPathComponent)
											.font(.caption)
											.lineLimit(1)
										Spacer()
										Button {
											withAnimation(.snappy(duration: 0.2)) {
												let remaining = viewModel.stagedFileURLs.filter { $0 != url }
												if remaining.isEmpty {
													viewModel.clearStagedFiles()
												} else {
													viewModel.stageFiles(remaining)
												}
											}
										} label: {
											Image(systemName: "xmark.circle.fill")
												.font(.caption)
												.foregroundStyle(.tertiary)
										}
										.buttonStyle(.plain)
									}
									.padding(.horizontal, 6)
									.padding(.vertical, 3)
								}
							}
						}
						.frame(maxHeight: 84)
					}
				}
			}
		}
		.padding(12)
		.frame(maxWidth: .infinity)
		.glassEffect(viewModel.isDropTargeted ? .regular.tint(.accentColor) : .regular, in: .rect(cornerRadius: 12))
	}

	private var stagedSummarySubtitle: String {
		let totalBytes = viewModel.stagedFileURLs.reduce(Int64(0)) { sum, url in
			let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
			return sum + Int64(size)
		}
		if totalBytes > 0 {
			let formatted = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
			return "\(formatted) · Click a device below to send"
		}
		return "Click a device below to start sending"
	}

	private func deviceRow(_ device: RemoteDeviceInfo) -> some View {
		HStack(spacing: 10) {
			Image(systemName: viewModel.deviceSymbol(for: device.type))
				.font(.title3)
				.frame(width: 24)
				.foregroundStyle(.primary)

			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 4) {
					Text(device.name)
						.font(.subheadline.weight(.medium))
						.lineLimit(1)
					if favourites.isFavourite(device.name) {
						Image(systemName: "star.fill")
							.font(.caption2)
							.foregroundStyle(.yellow)
					}
				}
				Text(viewModel.stagedFileURLs.isEmpty ? "Ready" : "Click Send to transfer")
					.font(.caption2)
					.foregroundStyle(.secondary)
			}

			Spacer()

			Button {
				viewModel.sendClipboard(to: device)
			} label: {
				Image(systemName: "doc.on.clipboard")
			}
			.buttonStyle(.glass)
			.controlSize(.small)
			.help("Send Clipboard")

			Button(viewModel.stagedFileURLs.isEmpty ? "Send…" : "Send") {
				viewModel.sendStagedFiles(to: device)
			}
			.buttonStyle(.glassProminent)
			.controlSize(.small)
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 8)
		.glassEffect(.regular, in: .rect(cornerRadius: 10))
	}

	private var historyTabContent: some View {
		VStack(spacing: 8) {
			if history.items.isEmpty {
				VStack(spacing: 6) {
					Image(systemName: "clock.arrow.circlepath")
						.font(.title2)
						.foregroundStyle(.secondary)
					Text("No Recent Transfers")
						.font(.subheadline.weight(.medium))
					Text("Files, links, and text you send or receive will appear here.")
						.font(.caption)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.center)
						.fixedSize(horizontal: false, vertical: true)
				}
				.frame(maxWidth: .infinity)
				.padding(.vertical, 36)
				.padding(.horizontal, 12)
			} else {
				HStack {
					Text("Recent")
						.font(.caption.weight(.semibold))
						.foregroundStyle(.secondary)
					Spacer()
					Button("Clear") {
						history.clear()
					}
					.buttonStyle(.borderless)
					.font(.caption)
				}

				ForEach(history.items) { item in
					Button {
						viewModel.revealHistoryItem(item)
					} label: {
						HStack(spacing: 10) {
							Image(systemName: historyIcon(for: item.kind))
								.foregroundStyle(item.kind.outgoing ? Color.accentColor : .green)
								.frame(width: 20)
							VStack(alignment: .leading, spacing: 2) {
								Text(item.title)
									.font(.subheadline)
									.lineLimit(1)
								Text("\(item.kind.outgoing ? "To" : "From") \(item.deviceName)")
									.font(.caption2)
									.foregroundStyle(.secondary)
							}
							Spacer()
							Image(systemName: "chevron.right")
								.font(.caption2)
								.foregroundStyle(.tertiary)
						}
						.padding(.horizontal, 10)
						.padding(.vertical, 8)
						.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
					.glassEffect(.regular, in: .rect(cornerRadius: 10))
				}
			}
		}
		.padding(12)
	}

	private var footerBar: some View {
		HStack {
			Button {
				viewModel.openReceivedFilesFolder()
			} label: {
				Label("Received Files", systemImage: "folder")
					.font(.caption)
			}
			.buttonStyle(.borderless)

			Spacer()

			Button("Quit") {
				viewModel.onQuit?()
			}
			.buttonStyle(.borderless)
			.font(.caption)
			.foregroundStyle(.secondary)
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 8)
	}

	private func historyIcon(for kind: HistoryKind) -> String {
		switch kind {
		case .receivedFile, .sentFile: return "doc"
		case .receivedLink, .sentLink: return "link"
		case .receivedText, .sentText: return "text.quote"
		}
	}

	private func handleDrop(providers: [NSItemProvider]) -> Bool {
		var urls: [URL] = []
		let group = DispatchGroup()
		for provider in providers {
			if provider.canLoadObject(ofClass: URL.self) {
				group.enter()
				_ = provider.loadObject(ofClass: URL.self) { url, _ in
					defer { group.leave() }
					if let url {
						urls.append(url)
					}
				}
			}
		}
		group.notify(queue: .main) {
			let existing = Set(viewModel.stagedFileURLs)
			let combined = viewModel.stagedFileURLs + urls.filter { !existing.contains($0) }
			viewModel.stageFiles(combined)
		}
		return true
	}
}
