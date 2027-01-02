import AppKit
import MapKit
import SwiftUI

/// The map with a clear layer above it that takes only ⇧-drags. Everything
/// else reaches MapKit, so panning works from on top of a pin too. Clicks are
/// read on their way there: MapKit's click recognizers hold on for the
/// double-click interval, and any recognizer beside them loses a quick click
/// on a second pin.
final class MapCanvasView: NSView {
    let mapView = MKMapView()
    private let areaView = MapAreaView()
    var onLayout: (() -> Void)?
    var onClick: ((CGPoint, Int, NSEvent.ModifierFlags) -> Void)?
    var onArea: ((CGRect) -> Void)? {
        get { areaView.onArea }
        set { areaView.onArea = newValue }
    }
    var isPin: ((CGPoint) -> Bool)?
    var isControl: ((CGPoint) -> Bool)? {
        get { areaView.isControl }
        set { areaView.isControl = newValue }
    }
    /// The person moves the map: whatever it was heading for no longer counts.
    var onTakeover: (() -> Void)?
    var onAppearance: (() -> Void)?
    private var monitor: Any?
    private var press: (point: CGPoint, isTaken: Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        mapView.preferredConfiguration = configuration
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        mapView.showsCompass = false
        mapView.showsZoomControls = true
        for subview in [mapView, areaView] as [NSView] {
            subview.frame = bounds
            subview.autoresizingMask = [.width, .height]
            addSubview(subview)
        }
        areaView.onClick = { [weak self] point, modifiers in self?.onClick?(point, 1, modifiers) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearance?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        press = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
            MainActor.assumeIsolated { self?.passes(event) ?? true } ? event : nil
        }
    }

    /// False keeps the event from MapKit: the second click on a pin opens it
    /// and must not zoom the map one step as well.
    private func passes(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return true }
        let point = convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            press = nil
            guard let content = window.contentView,
                  let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
                  hit.isDescendant(of: mapView) else { return true }
            let isTaken = event.clickCount == 2 && isPin?(point) ?? false
            press = (point, isTaken)
            if isControl?(point) ?? false { onTakeover?() }
            return !isTaken
        case .leftMouseDragged:
            guard let press else { return true }
            if !press.isTaken, hypot(point.x - press.point.x, point.y - press.point.y) > 3 {
                self.press = nil
                onTakeover?()
            }
            return !press.isTaken
        case .scrollWheel, .magnify, .smartMagnify:
            if bounds.contains(point) { onTakeover?() }
            return true
        default:
            guard let press else { return true }
            self.press = nil
            onClick?(press.point, event.clickCount, event.modifierFlags)
            return !press.isTaken
        }
    }
}

/// Draws the ⇧-drag rectangle. Without ⇧ it is not there for the pointer.
private final class MapAreaView: NSView {
    var onArea: ((CGRect) -> Void)?
    var onClick: ((CGPoint, NSEvent.ModifierFlags) -> Void)?
    var isControl: ((CGPoint) -> Bool)?
    private var start: CGPoint?
    private let shape = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.isHidden = true
        shape.lineWidth = 2
        layer?.addSublayer(shape)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent, start != nil || event.modifierFlags.contains(.shift),
              [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type), start != nil || isControl?(point) != true else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let rect = rect(to: event), max(rect.width, rect.height) > 4 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            shape.strokeColor = NSColor.louppeAccentColor.cgColor
            shape.fillColor = NSColor.louppeAccentColor.withAlphaComponent(0.12).cgColor
        }
        shape.frame = bounds
        shape.path = CGPath(rect: rect, transform: nil)
        shape.isHidden = false
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            start = nil
            shape.isHidden = true
        }
        guard let rect = rect(to: event) else { return }
        if min(rect.width, rect.height) > 8 {
            onArea?(rect)
        } else if max(rect.width, rect.height) <= 4 {
            onClick?(convert(event.locationInWindow, from: nil), event.modifierFlags)
        }
    }

    private func rect(to event: NSEvent) -> CGRect? {
        guard let start else { return nil }
        let end = convert(event.locationInWindow, from: nil)
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(bounds)
    }
}
