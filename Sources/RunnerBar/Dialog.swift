import AppKit

/// Standard alerts. Buttons say what they do instead of "OK".
@MainActor
enum Dialog {
    static func error(_ title: String, _ detail: String) { show(title, detail, style: .warning) }
    static func info(_ title: String, _ detail: String) { show(title, detail, style: .informational) }

    static func confirm(_ title: String, _ detail: String, action: String, cancel: String = L("취소", "Cancel")) -> Bool {
        let alert = make(title, detail, .warning, [action, cancel])
        // The dialog can appear while the user is typing elsewhere, so Return must not confirm it.
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\u{1b}"
        return run(alert)
    }

    /// Like `confirm`, with a milder second choice. Returns the index of the chosen action.
    static func confirm(_ title: String, _ detail: String, actions: (String, String)) -> Int? {
        let alert = make(title, detail, .warning, [actions.0, actions.1, L("취소", "Cancel")])
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[2].keyEquivalent = "\u{1b}"
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return 0
        case .alertSecondButtonReturn: return 1
        default: return nil
        }
    }

    static func number(_ title: String, _ detail: String, value: Int, range: ClosedRange<Int>, action: String) -> Int? {
        let field = NSTextField(string: String(value))
        field.alignment = .right
        field.frame = NSRect(x: 0, y: 0, width: 56, height: 24)
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.minimum = NSNumber(value: range.lowerBound)
        formatter.maximum = NSNumber(value: range.upperBound)
        field.formatter = formatter
        let stepper = NSStepper(frame: NSRect(x: 60, y: 0, width: 19, height: 24))
        stepper.minValue = Double(range.lowerBound)
        stepper.maxValue = Double(range.upperBound)
        stepper.integerValue = value
        field.target = stepper
        field.action = #selector(NSStepper.takeIntegerValueFrom(_:))
        stepper.target = field
        stepper.action = #selector(NSTextField.takeIntegerValueFrom(_:))
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
        box.addSubview(field)
        box.addSubview(stepper)
        let alert = make(title, detail, .informational, [action, L("취소", "Cancel")])
        alert.accessoryView = box
        alert.window.initialFirstResponder = field
        guard run(alert) else { return nil }
        return range.contains(field.integerValue) ? field.integerValue : nil
    }

    /// Returns the indexes of the checked options, or nil when cancelled.
    static func choose(_ title: String, _ detail: String, options: [String], on: Set<Int>, action: String) -> Set<Int>? {
        let boxes = options.enumerated().map { index, option in
            let box = NSButton(checkboxWithTitle: option, target: nil, action: nil)
            box.state = on.contains(index) ? .on : .off
            return box
        }
        let stack = NSStackView(views: boxes)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        let alert = make(title, detail, .warning, [action, L("취소", "Cancel")])
        alert.accessoryView = stack
        guard run(alert) else { return nil }
        return Set(boxes.indices.filter { boxes[$0].state == .on })
    }

    private static func show(_ title: String, _ detail: String, style: NSAlert.Style) {
        _ = run(make(title, detail, style, [L("확인", "OK")]))
    }

    private static func make(_ title: String, _ detail: String, _ style: NSAlert.Style, _ buttons: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = detail.count > 1200 ? String(detail.suffix(1200)) : detail
        for button in buttons { alert.addButton(withTitle: button) }
        return alert
    }

    private static func run(_ alert: NSAlert) -> Bool {
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
