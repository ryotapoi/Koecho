import AppKit
import KoechoCore
import KoechoPlatform

final class VoiceInputTextView: NSTextView, TextViewOperating {
  var acceptsEdit: ((InputPanelState.Action) -> Bool)?
  var onTextChanged: ((String) -> Void)?
  var onUnchangedCompositionCommitted: (() -> Void)?
  var onCompositionEnded: (() -> Void)?
  var onMarkedTextChanged: ((Bool) -> Void)?
  var onAddReplacementRule: ((String) -> Void)?
  var onCursorMoved: ((Int, Bool) -> Void)?
  var onVolatileFinalized: (() -> Void)?

  var placeholder: String? {
    didSet {
      guard placeholder != oldValue else { return }
      setAccessibilityPlaceholderValue(placeholder)
      needsDisplay = true
    }
  }

  private var isSuppressingCallbacks = false
  private var selectionBeforeDrag: [NSValue]?
  private var markedTextEdit: MarkedTextEdit?

  private enum MarkedTextEdit {
    case unchanged
    case changed
  }

  private(set) var volatileRange: NSRange?
  private var finalizedVoicePreview: FinalizedVoicePreview?

  private enum FinalizedVoicePreview {
    case retainedForConfirmation(NSRange)
    case local(PendingVoicePreview)
    case untrackedEdit
  }

  var hasDeletedVoicePreview: Bool {
    guard case .local(let preview) = finalizedVoicePreview else { return false }
    return preview.isDeleted
  }

  private var previewMatches: [ReplacementMatch] = []
  private var previewRules: [ReplacementRule] = []
  private var navigatedCandidate: (text: String, rules: [ReplacementRule], match: ReplacementMatch)?
  let caretReplacementPreview = CaretReplacementPreview()
  private var windowObservers: [NSObjectProtocol] = []

  private static let secondsHearingDotsOutlastVoice = 1.5
  private let hearingDots = HearingDotsView()
  private var hearingDotsPosition = 0
  private var hearingDotsExpiry: Timer?
  var isShowingHearingDots: Bool { hearingDots.isShowing }
  var hearingDotsFrame: NSRect { hearingDots.frame }

  var onDisplayTextChanged: (() -> Void)?
  private var onReplaceCandidate: (([ReplacementMatch]) -> Void)?

  isolated deinit {
    hearingDotsExpiry?.invalidate()
    for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
  }

  func synchronizeFromModel(text: String, isEditable: Bool) {
    // AppKit can clear its mark before finishing the text change and reenter SwiftUI during it.
    guard !isSuppressingCallbacks, markedTextEdit == nil else { return }
    if string != text, !hasMarkedText(), volatileRange == nil {
      replaceText(text)
    }
    self.isEditable = isEditable
  }

  func commitMarkedTextIfNeeded() {
    guard hasMarkedText() else { return }
    suppressCallbacks {
      editMarkedText {
        unmarkText()
        inputContext?.discardMarkedText()
      }
    }
  }

  func replaceText(_ text: String) {
    clearReplacementPreviews()
    suppressCallbacks {
      clearVolatileText()
      if finalizedVoicePreview != nil, !hasDeletedVoicePreview, !string.utf16.elementsEqual(text.utf16) {
        finalizedVoicePreview = .untrackedEdit
      }
      string = text
    }
    onDisplayTextChanged?()
  }

  func replaceText(_ text: String, selecting range: NSRange, applying edits: EditorReplacement?) {
    clearReplacementPreviews()
    suppressCallbacks {
      clearVolatileText()
      if case .local(var preview) = finalizedVoicePreview, !preview.isDeleted,
        !string.utf16.elementsEqual(text.utf16)
      {
        switch edits {
        case .automatic(let matches):
          preview.applyAutomaticReplacements(matches)
          finalizedVoicePreview = .local(preview)
        case .manual(let matches):
          for edit in matches.reversed() {
            trackUserEdit(in: edit.range, replacement: edit.replacement)
          }
        case nil:
          finalizedVoicePreview = .untrackedEdit
        }
      }
      string = text
      let length = (text as NSString).length
      let location = max(0, min(range.location, length))
      let selection = NSRange(location: location, length: max(0, min(range.length, length - location)))
      setSelectedRange(selection)
      scrollRangeToVisible(selection)
    }
    onDisplayTextChanged?()
  }

  @discardableResult
  func insertFinalizedText(_ text: String, at position: Int) -> String {
    let clampedPoint = min(position, (string as NSString).length)
    return replaceWithFinalizedText(text, in: NSRange(location: clampedPoint, length: 0))
  }

  private func replaceWithFinalizedText(_ text: String, in range: NSRange) -> String {
    clearReplacementPreviews()
    guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return "" }
    let adjustedText = removingDuplicateLeadingPunctuation(text, at: range.location)
    guard !adjustedText.isEmpty || range.length > 0 else { return "" }

    suppressCallbacks {
      storage.beginEditing()
      storage.replaceCharacters(
        in: range, with: NSAttributedString(string: adjustedText, attributes: typingAttributes)
      )
      storage.endEditing()
      scrollRangeToVisible(NSRange(location: range.location + adjustedText.utf16.count, length: 0))
    }
    return adjustedText
  }

  func makeFirstResponder(in panel: InputPanel) {
    panel.makeFirstResponder(self)
  }

  func setVolatileText(_ text: String, at insertionPoint: Int) {
    clearVolatileText()
    let storage = textStorage!
    let clampedPoint = min(insertionPoint, storage.length)
    let adjustedText = removingDuplicateLeadingPunctuation(text, at: clampedPoint)
    guard !adjustedText.isEmpty else { return }
    clearReplacementPreviews()
    hideHearingDots()
    let nsText = adjustedText as NSString

    suppressCallbacks {
      storage.beginEditing()
      storage.insert(
        NSAttributedString(string: adjustedText, attributes: typingAttributes), at: clampedPoint)
      storage.endEditing()
    }

    let range = NSRange(location: clampedPoint, length: nsText.length)
    volatileRange = range
    applyVolatileStyling(range)
    scrollRangeToVisible(NSRange(location: NSMaxRange(range), length: 0))
  }

  func clearVolatileText() {
    guard let range = volatileRange else { return }
    let storage = textStorage!
    guard range.location + range.length <= storage.length else {
      volatileRange = nil
      return
    }

    suppressCallbacks {
      storage.beginEditing()
      storage.deleteCharacters(in: range)
      storage.endEditing()
    }

    volatileRange = nil
    onDisplayTextChanged?()
  }

  func finalizeVolatileText() {
    _ = finalizeVolatileText(retainingForConfirmation: false)
  }

  func retainVolatileTextForConfirmation() -> Int? {
    finalizeVolatileText(retainingForConfirmation: true)
  }

  private func finalizeVolatileText(retainingForConfirmation: Bool) -> Int? {
    guard let range = volatileRange else { return nil }
    let storage = textStorage!
    guard range.location + range.length <= storage.length else {
      volatileRange = nil
      return nil
    }

    suppressCallbacks {
      storage.beginEditing()
      // Restore typing attributes so finalized text retains an explicit color in dark mode.
      storage.setAttributes(typingAttributes, range: range)
      storage.endEditing()
      layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
      layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
    }

    volatileRange = nil
    finalizedVoicePreview = retainingForConfirmation
      ? .retainedForConfirmation(range)
      : .local(PendingVoicePreview(range: UTF16Range(utf16NSRange: range)))
    onDisplayTextChanged?()
    return NSMaxRange(range)
  }

  func forgetFinalizedVoicePreview() {
    finalizedVoicePreview = nil
  }

  private func trackUserEdit(in range: UTF16Range, replacement: String) {
    guard case .local(var preview) = finalizedVoicePreview else { return }
    preview.applyUserEdit(ReplacementMatch(range: range, replacement: replacement))
    finalizedVoicePreview = .local(preview)
  }

  func finalizeSpeechForConfirmation(_ text: String, at insertionPoint: Int) -> Int? {
    defer { forgetFinalizedVoicePreview() }

    let range: NSRange
    switch (finalizedVoicePreview, text.isEmpty) {
    case (.retainedForConfirmation(let previewRange), _):
      range = previewRange
    case (.local, _), (.untrackedEdit, _), (_, true):
      return nil
    case (nil, false):
      range = NSRange(location: min(insertionPoint, (string as NSString).length), length: 0)
    }
    let insertedText = replaceWithFinalizedText(text, in: range)
    return range.location + insertedText.utf16.count
  }

  var finalizedString: String {
    guard let range = volatileRange else { return string }
    let nsString = string as NSString
    guard range.location + range.length <= nsString.length else { return string }
    let mutable = NSMutableString(string: nsString)
    mutable.deleteCharacters(in: range)
    return mutable as String
  }

  private func applyVolatileStyling(_ range: NSRange) {
    guard let layoutManager else { return }
    layoutManager.addTemporaryAttribute(
      .foregroundColor,
      value: NSColor.secondaryLabelColor,
      forCharacterRange: range
    )
    layoutManager.addTemporaryAttribute(
      .backgroundColor,
      value: NSColor.systemGray.withAlphaComponent(0.1),
      forCharacterRange: range
    )
  }

  private func removingDuplicateLeadingPunctuation(_ text: String, at insertionPoint: Int) -> String
  {
    guard let storage = textStorage, insertionPoint > 0, insertionPoint <= storage.length,
      let first = text.first, first.isPunctuation
    else { return text }
    let previous = (storage.string as NSString).substring(with: NSRange(location: insertionPoint - 1, length: 1))
    return previous == String(first) ? String(text.dropFirst()) : text
  }

  private func suppressCallbacks(_ operation: () -> Void) {
    let wasSuppressingCallbacks = isSuppressingCallbacks
    isSuppressingCallbacks = true
    operation()
    isSuppressingCallbacks = wasSuppressingCallbacks
    if placeholder != nil { needsDisplay = true }
  }

  func showReplacementCandidates(
    _ matches: [ReplacementMatch], rules: [ReplacementRule] = [],
    onReplace: @escaping ([ReplacementMatch]) -> Void
  ) {
    if previewMatches != matches || previewRules != rules || onReplaceCandidate == nil {
      resetCaretReplacementPreview()
    }
    previewRules = rules
    previewMatches = matches
    onReplaceCandidate = onReplace
    refreshCaretReplacementPreview()
    needsDisplay = true
  }

  func clearReplacementPreviews() {
    resetCaretReplacementPreview()
    previewMatches = []
    onReplaceCandidate = nil
    needsDisplay = true
  }

  func navigatedReplacementTarget(rules: [ReplacementRule]) -> ReplacementMatch? {
    guard let navigatedCandidate, navigatedCandidate.rules == rules,
      navigatedCandidate.text.utf16.elementsEqual(string.utf16),
      selectedRanges.count == 1,
      UTF16Range(utf16NSRange: selectedRange()) == UTF16Range(location: navigatedCandidate.match.range.location, length: 0)
    else { return nil }
    return navigatedCandidate.match
  }

  func moveCaret(to candidate: ReplacementMatch, rules: [ReplacementRule]) {
    let caret = UTF16Range(location: candidate.range.location, length: 0).nsRange
    setSelectedRange(caret)
    scrollRangeToVisible(caret)
    navigatedCandidate = (string, rules, candidate)
    refreshCaretReplacementPreview()
  }

  private func caretPreviewSnapshot() -> CaretReplacementPreview.Snapshot? {
    guard isEditable, !isHiddenOrHasHiddenAncestor,
      let window, window.isVisible, window.isKeyWindow, window.firstResponder === self,
      !hasMarkedText(), volatileRange == nil, onReplaceCandidate != nil,
      selectedRanges.count == 1, selectedRange().length == 0,
      let match = navigatedReplacementTarget(rules: previewRules)
        ?? replacementTargets(previewMatches, selection: UTF16Range(utf16NSRange: selectedRange())).first,
      match.range.location >= 0, match.range.upperBound <= (string as NSString).length
    else { return nil }
    return .init(text: string, caret: selectedRange().location, match: match)
  }

  private func resetCaretReplacementPreview() {
    navigatedCandidate = nil
    caretReplacementPreview.cancel()
  }

  private func refreshCaretReplacementPreview() {
    caretReplacementPreview.update(
      caretPreviewSnapshot(), current: { [weak self] in self?.caretPreviewSnapshot() },
      onChange: { [weak self] in
        guard let self else { return }
        needsDisplay = true
        if isShowingHearingDots { _ = placeHearingDots() }
      })
  }

  override var acceptsFirstResponder: Bool { isEditable && super.acceptsFirstResponder }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      // NSWindow installs its first responder after this callback returns.
      DispatchQueue.main.async { [weak self] in self?.refreshCaretReplacementPreview() }
    }
    return result
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result {
      resetCaretReplacementPreview()
    }
    return result
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    resetCaretReplacementPreview()
    for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
    windowObservers.removeAll()
    super.viewWillMove(toWindow: newWindow)
    guard let newWindow else { return }
    for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
      windowObservers.append(NotificationCenter.default.addObserver(
        forName: name, object: newWindow, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.resetCaretReplacementPreview() }
      })
    }
    windowObservers.append(NotificationCenter.default.addObserver(
      forName: NSWindow.didBecomeKeyNotification, object: newWindow, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshCaretReplacementPreview() }
    })
  }

  override var isHidden: Bool {
    didSet {
      if isHidden {
        resetCaretReplacementPreview()
      } else {
        refreshCaretReplacementPreview()
      }
    }
  }

  override var isEditable: Bool {
    get { super.isEditable }
    set {
      guard newValue != super.isEditable else { return }
      if !newValue {
        // AppKit otherwise clears the mark by asking to edit after the panel has locked.
        commitMarkedTextIfNeeded()
      }
      super.isEditable = newValue
      if !newValue {
        resetCaretReplacementPreview()
        hideHearingDots()
      }
    }
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    guard isEditable, acceptsEdit?(.markJapanese) != false else { return }
    resetCaretReplacementPreview()
    editMarkedText {
      super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }
    onMarkedTextChanged?(hasMarkedText() && markedRange().length > 0)
  }

  override func unmarkText() {
    resetCaretReplacementPreview()
    editMarkedText {
      super.unmarkText()
      onDisplayTextChanged?()
    }
    refreshCaretReplacementPreview()
  }

  // AppKit can unmark text from inside an insertion or a marked-text update.
  private func editMarkedText(_ operation: () -> Void) {
    guard markedTextEdit == nil, hasMarkedText() else {
      operation()
      return
    }
    markedTextEdit = .unchanged
    operation()
    let didChange = markedTextEdit == .changed
    markedTextEdit = nil
    let ended = !hasMarkedText()
    if ended { onCompositionEnded?() }
    if didChange {
      onTextChanged?(string)
    } else if ended, !isSuppressingCallbacks {
      onUnchangedCompositionCommitted?()
    }
  }

  func showHearingDots(at position: Int) {
    guard isEditable, volatileRange == nil else { return }
    hearingDotsPosition = position
    if hearingDots.superview == nil { addSubview(hearingDots) }
    guard placeHearingDots() else {
      hideHearingDots()
      return
    }
    hearingDots.show()
    hearingDotsExpiry?.invalidate()
    let expiry = Timer(timeInterval: Self.secondsHearingDotsOutlastVoice, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.hideHearingDots() }
    }
    hearingDotsExpiry = expiry
    RunLoop.main.add(expiry, forMode: .common)
  }

  func hideHearingDots() {
    hearingDotsExpiry?.invalidate()
    hearingDotsExpiry = nil
    hearingDots.hide()
  }

  private func placeHearingDots() -> Bool {
    let position = hasMarkedText() ? NSMaxRange(markedRange()) : min(hearingDotsPosition, (string as NSString).length)
    guard let caretRect = caretRect(at: position) else { return false }
    let fontSize = font?.pointSize ?? NSFont.systemFontSize
    func placement(isBelow: Bool) -> NSRect {
      var frame = hearingDots.frame(nextTo: caretRect, fontSize: fontSize, isBelow: isBelow)
      frame.origin.x = max(visibleRect.minX, min(frame.minX, visibleRect.maxX - frame.width))
      return frame
    }
    let (below, above) = (placement(isBelow: true), placement(isBelow: false))
    let candidateWindowCoversBelow = hasMarkedText()
    let placements = candidateWindowCoversBelow ? [above, below] : [below, above]
    let label = caretReplacementLabelLayout()?.frame
    let unobstructed = placements.first { placement in
      visibleRect.contains(placement) && label.map { !$0.intersects(placement) } ?? true
    }
    hearingDots.place(at: unobstructed ?? below, fontSize: fontSize)
    return true
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if isShowingHearingDots { _ = placeHearingDots() }
  }

  private func caretRect(at position: Int) -> NSRect? {
    guard let window else { return nil }
    let screenRect = firstRect(forCharacterRange: NSRange(location: position, length: 0), actualRange: nil)
    return convert(window.convertFromScreen(screenRect), from: nil)
  }

  private func caretReplacementLabelLayout() -> (frame: NSRect, label: NSAttributedString)? {
    guard let snapshot = caretReplacementPreview.displayed,
      snapshot == caretPreviewSnapshot(), let caretRect = caretRect(at: snapshot.caret) else { return nil }
    // An insertion rectangle can have zero width; give visibility testing a pixel of area.
    guard visibleRect.intersects(caretRect.insetBy(dx: -1, dy: 0)) else { return nil }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    let label = NSAttributedString(string: snapshot.label, attributes: [
      .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
      .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
    let width = max(1, min(320, visibleRect.width - 16))
    let measured = label.boundingRect(with: NSSize(width: max(1, width - 16), height: .greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading])
    let size = NSSize(width: min(width, ceil(measured.width) + 16),
                      height: min(visibleRect.height - 8, ceil(measured.height) + 12))
    let x = max(visibleRect.minX + 4, min(caretRect.minX, visibleRect.maxX - size.width - 4))
    var y = caretRect.maxY + 4
    if y + size.height > visibleRect.maxY - 4 { y = caretRect.minY - size.height - 4 }
    y = max(visibleRect.minY + 4, y)
    return (NSRect(origin: NSPoint(x: x, y: y), size: size), label)
  }

  private func drawCaretReplacementPreview() {
    guard let (rect, label) = caretReplacementLabelLayout() else { return }
    NSColor.controlBackgroundColor.setFill()
    let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
    path.fill()
    NSColor.separatorColor.setStroke()
    path.stroke()
    label.draw(with: rect.insetBy(dx: 8, dy: 6), options: [.usesLineFragmentOrigin, .usesFontLeading])
  }

  override func draw(_ dirtyRect: NSRect) {
    // Keep wantsUpdateLayer false: layer updates bypass this underline drawing path.
    super.draw(dirtyRect)
    drawPlaceholder()
    drawReplacementUnderlines()
    drawCaretReplacementPreview()
  }

  private func drawPlaceholder() {
    guard let placeholder, string.isEmpty, let font else { return }
    let padding = textContainer?.lineFragmentPadding ?? 0
    placeholder.draw(
      at: NSPoint(x: textContainerOrigin.x + padding, y: textContainerOrigin.y),
      withAttributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
  }

  private func drawReplacementUnderlines() {
    guard !previewMatches.isEmpty,
      let layoutManager, let textContainer
    else { return }
    let origin = textContainerOrigin
    let nsString = string as NSString
    let underlineColor = NSColor.controlAccentColor

    for match in previewMatches {
      guard match.range.location >= 0,
        match.range.upperBound <= nsString.length
      else { continue }

      let glyphRange = layoutManager.glyphRange(
        forCharacterRange: match.nsRange(),
        actualCharacterRange: nil
      )

      layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) {
        _, _, _, effectiveRange, _ in
        let clippedRange = NSIntersectionRange(glyphRange, effectiveRange)
        guard clippedRange.length > 0 else { return }
        let lineRect = layoutManager.boundingRect(
          forGlyphRange: clippedRange,
          in: textContainer
        )
        let viewRect = lineRect.offsetBy(dx: origin.x, dy: origin.y)

        underlineColor.setStroke()
        let linePath = NSBezierPath()
        let lineY = viewRect.maxY - 1
        linePath.move(to: NSPoint(x: viewRect.minX, y: lineY))
        linePath.line(to: NSPoint(x: viewRect.maxX, y: lineY))
        linePath.lineWidth = 2
        linePath.stroke()
      }
    }
  }

  override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool
  {
    if !isSuppressingCallbacks {
      guard isEditable else { return false }
      let deletesSpeech = replacementString?.isEmpty == true && containsSpeech(in: affectedCharRange)
      guard acceptsEdit?(deletesSpeech ? .deleteSpeech : .edit) != false else { return false }
    }
    resetCaretReplacementPreview()
    if let range = volatileRange, !isSuppressingCallbacks {
      if let storage = textStorage, range.location + range.length <= storage.length {
        finalizeVolatileText()
        onVolatileFinalized?()
      } else {
        clearVolatileText()
      }
    }
    let isAllowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    if isAllowed, !isSuppressingCallbacks, let replacementString {
      trackUserEdit(in: UTF16Range(utf16NSRange: affectedCharRange), replacement: replacementString)
    }
    return isAllowed
  }

  private func containsSpeech(in range: NSRange) -> Bool {
    if let volatileRange { return NSIntersectionRange(volatileRange, range).length > 0 }
    if case .local(let preview) = finalizedVoicePreview {
      return preview.affectsVoice(UTF16Range(utf16NSRange: range))
    }
    return false
  }

  override func didChangeText() {
    if placeholder != nil { needsDisplay = true }
    clearReplacementPreviews()
    super.didChangeText()
    guard !isSuppressingCallbacks else { return }
    if markedTextEdit != nil {
      markedTextEdit = .changed
    } else {
      onTextChanged?(string)
    }
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    guard isEditable || isSuppressingCallbacks else { return }
    editMarkedText {
      super.insertText(string, replacementRange: replacementRange)
    }
  }

  override func setSelectedRanges(
    _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool
  ) {
    resetCaretReplacementPreview()
    let previousSelection = selectedRanges
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
    if !isSuppressingCallbacks {
      if stillSelectingFlag {
        selectionBeforeDrag = selectionBeforeDrag ?? previousSelection
      } else {
        let moved = selectedRanges != (selectionBeforeDrag ?? previousSelection)
        selectionBeforeDrag = nil
        onCursorMoved?(selectedRange().location, moved)
      }
    }
    if !stillSelectingFlag { refreshCaretReplacementPreview() }
  }

  override func mouseDown(with event: NSEvent) {
    let hadNavigationTarget = navigatedCandidate != nil
    if hadNavigationTarget { resetCaretReplacementPreview() }
    super.mouseDown(with: event)
    if hadNavigationTarget { refreshCaretReplacementPreview() }
  }

  override func keyDown(with event: NSEvent) {
    let hadNavigationTarget = navigatedCandidate != nil
    if hadNavigationTarget { resetCaretReplacementPreview() }
    super.keyDown(with: event)
    if hadNavigationTarget { refreshCaretReplacementPreview() }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    // AppKit may select the clicked word while building its standard menu.
    let selectionBeforeMenu = UTF16Range(utf16NSRange: selectedRange())
    let menu = super.menu(for: event) ?? NSMenu()
    var appItems: [NSMenuItem] = []
    if isEditable, !hasMarkedText(), volatileRange == nil,
      let onReplaceCandidate, let character = replacementCharacter(at: convert(event.locationInWindow, from: nil))
    {
      let usesSelection = selectionBeforeMenu.contains(character)
      let targets = usesSelection
        ? replacementTargets(previewMatches, selection: selectionBeforeMenu)
        : previewMatches.filter { $0.range.contains(character) }.prefix(1).map { $0 }
      if !targets.isEmpty {
        let item = NSMenuItem(
          title: usesSelection ? String(localized: "Replace Selection") : String(localized: "Replace This Occurrence"),
          action: #selector(replaceOccurrenceFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = ReplacementMenuAction { onReplaceCandidate(targets) }
        appItems.append(item)
      }
    }
    if selectedRange().length > 0 {
      let item = NSMenuItem(
        title: String(localized: "Add Replacement Rule\u{2026}"),
        action: #selector(addReplacementRuleFromMenu(_:)), keyEquivalent: "")
      item.target = self
      appItems.append(item)
    }
    if !appItems.isEmpty {
      if let firstItem = menu.items.first, !firstItem.isSeparatorItem {
        menu.insertItem(.separator(), at: 0)
      }
      for (index, item) in appItems.enumerated() {
        menu.insertItem(item, at: index)
      }
    }
    return menu
  }

  private func replacementCharacter(at point: NSPoint) -> Int? {
    guard let layoutManager, let textContainer else { return nil }
    let containerPoint = NSPoint(
      x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    let glyph = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
    guard glyph < layoutManager.numberOfGlyphs,
      layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        .contains(containerPoint)
    else { return nil }
    let character = layoutManager.characterIndexForGlyph(at: glyph)
    return character
  }

  @objc private func replaceOccurrenceFromMenu(_ sender: NSMenuItem) {
    (sender.representedObject as? ReplacementMenuAction)?.perform()
  }

  private final class ReplacementMenuAction: NSObject {
    let perform: () -> Void
    init(perform: @escaping () -> Void) { self.perform = perform }
  }

  @objc private func addReplacementRuleFromMenu(_ sender: Any?) {
    let range = selectedRange()
    guard range.length > 0,
      range.location + range.length <= (string as NSString).length
    else { return }
    let selectedText = (string as NSString).substring(with: range)
    onAddReplacementRule?(selectedText)
  }
}

@MainActor
final class CaretReplacementPreview {
  struct Snapshot: Equatable {
    let text: String
    let caret: Int
    let match: ReplacementMatch

    var label: String {
      let original = (text as NSString).substring(with: match.nsRange())
      return "\(original) → \(match.replacement.isEmpty ? "∅" : match.replacement)"
    }
  }

  private(set) var timer: Timer?
  private(set) var displayed: Snapshot?
  private var pending: Snapshot?
  private var generation = 0
  private var onChange: (() -> Void)?

  func cancel() {
    generation += 1
    timer?.invalidate()
    timer = nil
    pending = nil
    displayed = nil
    onChange?()
  }

  func update(_ snapshot: Snapshot?, current: @escaping @MainActor () -> Snapshot?, onChange: @escaping () -> Void) {
    if let snapshot, snapshot == pending || snapshot == displayed { return }
    if snapshot == nil, pending == nil, displayed == nil { return }
    cancel()
    self.onChange = onChange
    guard let snapshot else { return }
    pending = snapshot
    let reservation = generation
    let timer = Timer(timeInterval: 0.7, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.generation == reservation else { return }
        self.timer = nil
        self.pending = nil
        guard current() == snapshot else { return }
        self.displayed = snapshot
        self.onChange?()
      }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
}
