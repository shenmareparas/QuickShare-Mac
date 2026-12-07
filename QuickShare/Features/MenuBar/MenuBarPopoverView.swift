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

			Picker("", selection: $viewModel.selectedTab) {
				ForEach(PopoverTab.allCases) { tab in
					Text(tab.rawValue).tag(tab)
				}
			}
			.pickerStyle(.segmented)
			.padding(.horizontal, 12)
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
			.frame(maxHeight: 340)

			Divider()

			footerBar
		}
		.frame(width: 360)
		.onDrop(of: [.fileURL], isTargeted: $viewModel.isDropTargeted) { providers in
			handleDrop(providers: providers)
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
				.font(.caption.weight(.medium))
				.contentTransition(.symbolEffect(.replace))
			}
			.buttonStyle(.glass)
			.controlSize(.small)
			.help(settings.visible ? "Visible to nearby devices" : "Hidden from nearby devices")

			Button {
				viewModel.onOpenPreferences?()
			} label: {
				Image(systemName: "gearshape")
			}
			.buttonStyle(.glass)
			.controlSize(.small)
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
					ContentUnavailableView {
						Label("Scanning for Devices", systemImage: "antenna.radiowaves.left.and.right")
					} description: {
						Text("Make sure Quick Share is open and visible on your nearby Android or Mac device.")
					}
					.frame(maxWidth: .infinity)
					.padding(.vertical, 16)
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
				}
			} else {
				HStack(spacing: 10) {
					Image(systemName: "doc.on.doc.fill")
						.font(.title3)
						.foregroundStyle(.tint)
					VStack(alignment: .leading, spacing: 2) {
						Text(viewModel.stagedFileURLs.count == 1
							? viewModel.stagedFileURLs[0].lastPathComponent
							: "\(viewModel.stagedFileURLs.count) files ready to send")
							.font(.subheadline.weight(.medium))
							.lineLimit(1)
						Text("Click a device below to start sending")
							.font(.caption)
							.foregroundStyle(.secondary)
					}
					Spacer()
					Button("Clear") {
						viewModel.clearStagedFiles()
					}
					.buttonStyle(.borderless)
					.font(.caption)
				}
			}
		}
		.padding(12)
		.frame(maxWidth: .infinity)
		.glassEffect(viewModel.isDropTargeted ? .regular.tint(.accentColor) : .regular, in: .rect(cornerRadius: 12))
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
				ContentUnavailableView {
					Label("No Recent Transfers", systemImage: "clock.arrow.circlepath")
				} description: {
					Text("Files, links, and text you send or receive will appear here.")
				}
				.frame(maxWidth: .infinity)
				.padding(.vertical, 24)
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
			if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
				group.enter()
				provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
					defer { group.leave() }
					if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
						urls.append(url)
					} else if let url = item as? URL {
						urls.append(url)
					}
				}
			}
		}
		group.notify(queue: .main) {
			viewModel.stageFiles(urls)
		}
		return true
	}
}
