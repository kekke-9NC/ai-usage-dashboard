import AppKit
import SwiftUI

enum PanelGeometry {
    // 857 pt was measured from the previous three-section layout in the synced fixture.
    static func height(expanded: Bool) -> CGFloat { expanded ? 857 : 404 }
    static func width(expanded: Bool) -> CGFloat { expanded ? 340 : 304 }

    static func screenIndex(for position: CGPoint, screenFrames: [CGRect]) -> Int? {
        // The saved point is the panel's top left; pick the screen just inside it.
        let position = CGPoint(x: position.x + 1, y: position.y - 1)
        return screenFrames.indices.min { first, second in
            distanceSquared(from: position, to: screenFrames[first])
                < distanceSquared(from: position, to: screenFrames[second])
        }
    }

    static func frame(at position: CGPoint?, size: CGSize, visibleFrame: CGRect) -> CGRect {
        let bounds = visibleFrame.insetBy(
            dx: min(12, max(0, (visibleFrame.width - 1) / 2)),
            dy: min(12, max(0, (visibleFrame.height - 1) / 2))
        )
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        let target = position ?? CGPoint(x: visibleFrame.maxX - width - 24, y: visibleFrame.maxY - 24)
        let x = min(max(target.x, bounds.minX), bounds.maxX - width)
        let y = min(max(target.y - height, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func distanceSquared(from point: CGPoint, to frame: CGRect) -> CGFloat {
        let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return dx * dx + dy * dy
    }
}

@MainActor
final class WidgetPanelController {
    private final class WidgetPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private let model: WidgetState
    private let panel: WidgetPanel
    private var contentHeight: CGFloat
    private var desiredPosition: CGPoint?
    private var dragOffset: CGPoint?

    var isVisible: Bool { panel.isVisible }

    init(model: WidgetState, menu: NSMenu) {
        self.model = model
        let expanded = model.preferences.isExpanded
        contentHeight = PanelGeometry.height(expanded: expanded)
        desiredPosition = model.preferences.position
        panel = WidgetPanel(
            contentRect: CGRect(x: 0, y: 0, width: PanelGeometry.width(expanded: expanded), height: contentHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.title = "AI Usage Widget"
        panel.identifier = NSUserInterfaceItemIdentifier("widget.panel")
        panel.setAccessibilityIdentifier("widget.panel")
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isRestorable = false
        panel.animationBehavior = .none

        let hosting = NSHostingView(rootView: WidgetView(
            model: model,
            menu: menu,
            reportHeight: { [weak self] in self?.reportHeight($0) },
            drag: { [weak self] in self?.drag(translation: $0) },
            endDrag: { [weak self] in self?.endDrag() }
        ))
        hosting.sizingOptions = []
        panel.contentView = hosting

        applyPreferences()
        positionPanel(remember: true)
    }

    func applyPreferences() {
        Self.applyPlacement(to: panel, layer: model.preferences.layer, allSpaces: model.preferences.allSpaces)
        panel.alphaValue = model.preferences.opacity

        switch model.preferences.appearance {
        case .system: panel.appearance = nil
        case .light: panel.appearance = NSAppearance(named: .aqua)
        case .dark: panel.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static func applyPlacement(to panel: NSPanel, layer: WidgetLayer, allSpaces: Bool) {
        // The desktop icon level keeps the panel above the wallpaper and behind normal windows.
        let level = layer == .desktop
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            : .floating
        if panel.level != level { panel.level = level }
        if panel.canHide { panel.canHide = false }

        var behavior: NSWindow.CollectionBehavior = [.stationary, .ignoresCycle]
        if allSpaces {
            behavior.insert(.canJoinAllSpaces)
            if layer == .floating {
                behavior.insert(.fullScreenAuxiliary)
            }
        }
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
    }

    func show(focus: Bool = false) {
        positionPanel()
        if focus {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        model.setVisible(true)
        if focus { model.refresh() }
    }

    func hide() {
        dragOffset = nil
        panel.orderOut(nil)
        model.setVisible(false)
    }

    func displayConfigurationChanged() {
        dragOffset = nil
        positionPanel(remember: true)
    }

    private func reportHeight(_ measuredHeight: CGFloat) {
        guard measuredHeight.isFinite, measuredHeight > 0 else { return }
        let targetHeight = PanelGeometry.height(expanded: model.preferences.isExpanded)
        guard targetHeight != contentHeight else { return }
        contentHeight = targetHeight
        DispatchQueue.main.async { [weak self] in
            self?.positionPanel()
        }
    }

    private func drag(translation: CGSize) {
        let location = NSEvent.mouseLocation
        let offset = dragOffset ?? CGPoint(
            x: location.x - translation.width - panel.frame.minX,
            y: location.y + translation.height - panel.frame.minY
        )
        dragOffset = offset
        panel.setFrameOrigin(CGPoint(x: location.x - offset.x, y: location.y - offset.y))
    }

    private func endDrag() {
        guard dragOffset != nil else { return }
        dragOffset = nil
        desiredPosition = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        positionPanel(remember: true)
    }

    private func positionPanel(remember: Bool = false) {
        guard dragOffset == nil else { return }
        let screens = NSScreen.screens
        let index = desiredPosition.flatMap { position in
            PanelGeometry.screenIndex(for: position, screenFrames: screens.map(\.frame))
        }
        guard let screen = index.map({ screens[$0] }) ?? NSScreen.main ?? screens.first else { return }
        let frame = PanelGeometry.frame(
            at: desiredPosition,
            size: CGSize(width: PanelGeometry.width(expanded: model.preferences.isExpanded), height: contentHeight),
            visibleFrame: screen.visibleFrame
        )
        if panel.frame != frame {
            panel.setFrame(frame, display: panel.isVisible)
            panel.invalidateShadow()
        }
        if remember || desiredPosition == nil {
            desiredPosition = CGPoint(x: frame.minX, y: frame.maxY)
            model.preferences.position = desiredPosition
        }
    }
}
