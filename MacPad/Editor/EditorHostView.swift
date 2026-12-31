import AppKit

/// A clipped native boundary between the window layout and AppKit's scrolling content.
final class EditorHostView: NSView {
    private var onAttached: ((EditorHostView) -> Void)?
    private var scheduled = false
    private let scrollView: NSScrollView

    init(scrollView: NSScrollView, onAttached: ((EditorHostView) -> Void)? = nil) {
        self.onAttached = onAttached
        self.scrollView = scrollView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        scrollView.removeFromSuperview()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); scheduleAttachment() }
    override func layout() { super.layout(); scheduleAttachment() }
    private func scheduleAttachment() {
        guard window != nil, bounds.width > 0, bounds.height > 0, onAttached != nil, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard self.window != nil, self.bounds.width > 0, self.bounds.height > 0,
                  self.scrollView.superview === self else { return }
            // Finish native tiling before restoring document coordinates or focus.
            self.layoutSubtreeIfNeeded()
            self.scrollView.layoutSubtreeIfNeeded()
            guard self.scrollView.contentSize.width > 0, self.scrollView.contentSize.height > 0 else { return }
            let callback = self.onAttached
            self.onAttached = nil
            callback?(self)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}
