import Combine
import SwiftUI

@MainActor
final class InputPanelLanguages {
  var locales: [String] = []
  private var refreshOwner = AsyncOperationOwner()
  let publisher: AnyPublisher<[String], Never>
  let subject = PassthroughSubject<[String], Never>()

  func refresh(load: () async -> [String]) async {
    let items = await load()
    locales = items
  }

  func refreshInTask(load: @escaping () async -> [String]) {
    Task { [weak self] in
      self?.locales = await load()
    }
  }

  func ownedRefresh(load: () async -> [String], other: InputPanelLanguages) async {
    let token = refreshOwner.begin()
    let items = await load()
    var locales = items
    locales = []
    other.locales = items
    refreshOwner.applyIfCurrent(token) {
      self.locales = items
    }
    publisher.sink { value in
      self.locales = value
    }
  }

  func fakeRefresh(load: () async -> [String], other: FakeOwner) async {
    let items = await load()
    other.applyIfCurrent(1) {
      self.locales = items
    }
  }
}

enum Namespace {
  static func load(fetch: () async -> [String]) async {
    var items = await fetch()
    items = []
  }
}

extension InputPanelLanguages {
  func extensionRefresh(load: () async -> [String]) async {
    let items = await load()
    locales = items
  }

  func extensionRefreshWithLocal(load: () async -> [String]) async {
    var locales = await load()
    locales = []
    self.locales = locales
  }

  func sink(_ callback: () -> Void) { callback() }

  func refreshThroughSynchronousHelper(load: () async -> [String]) async {
    let items = await load()
    sink {
      self.locales = items
    }
    self.sink {
      self.locales = items
    }
  }

  func applyThroughToken(load: () async -> [String]) async {
    let token = self.refreshOwner.begin()
    let items = await load()
    token.applyIfCurrent(refreshOwner.current) {
      self.locales = items
    }
  }
}

struct NonOwnerView: View {
  var locales: [String] {
    get { [] }
    nonmutating set {}
  }

  var body: some View { EmptyView() }

  func refresh(load: () async -> [String]) async {
    let items = await load()
    self.locales = items
    locales = items
  }
}

extension CrossFileOwner {
  func refresh(load: () async -> [String]) async {
    self.locales = await load()
  }

  func refreshImplicitly(load: () async -> [String]) async {
    let items = await load()
    locales = items
  }
}

extension CrossFileView {
  func refresh(load: () async -> [String]) async {
    let items = await load()
    self.locales = items
  }
}

extension InputPanelLanguages {
  func specializedTask(load: @escaping () async -> [String]) {
    Task<Void, Never> {
      let items = await load()
      self.locales = items
    }
  }

  func subscribeAfterAwait(load: () async -> [String]) async {
    let items = await load()
    subject.map { $0 + items }.sink {
      self.locales = $0
    }
  }

  func refreshOrInitialize(refresh: Bool, load: () async -> [String]) async {
    if refresh {
      _ = await load()
      return
    }
    self.locales = []
  }

  func refreshThenInitialize(refresh: Bool, load: () async -> [String]) async {
    if refresh {
      _ = await load()
    }
    self.locales = []
  }

  func initializeInElse(refresh: Bool, load: () async -> [String]) async {
    if refresh {
      _ = await load()
    } else {
      self.locales = []
    }
  }
}

@MainActor
final class ControlFlowOwner {
  var locales: [String] = []
  private var owner = AsyncOperationOwner()

  func initializeOrExit(useCached: Bool, load: () async -> [String]) async {
    guard useCached else {
      _ = await load()
      return
    }
    self.locales = []
  }

  func initializeAfterCondition(isReady: () async -> Bool) async {
    guard await isReady() else { return }
    self.locales = []
  }

  func initializeAfterLoad(load: () async -> [String]) async {
    let items = await load()
    guard !items.isEmpty else { return }
    locales = items
  }

  func updateBeforeExit(useCached: Bool, load: () async -> [String]) async {
    guard useCached else {
      self.locales = await load()
      return
    }
  }

  func cleanupAfterLoad(load: () async -> [String]) async {
    defer { self.locales = [] }
    _ = await load()
  }

  func cleanupOnEitherExit(useCached: Bool, load: () async -> [String]) async {
    defer { self.locales = [] }
    guard useCached else {
      _ = await load()
      return
    }
    self.locales = []
  }

  func cleanupOnSuccessOnly(useCached: Bool, load: () async -> [String]) async {
    guard useCached else {
      _ = await load()
      return
    }
    defer { self.locales = [] }
    locales.append("cached")
  }

  func cleanupBeforeLoad(load: () async -> [String]) async {
    if locales.isEmpty {
      defer { self.locales = [] }
      locales.append("cached")
    }
    _ = await load()
  }

  func ownedCleanupAfterLoad(load: () async -> [String]) async {
    let token = owner.begin()
    defer {
      owner.applyIfCurrent(token) {
        self.locales = []
      }
    }
    _ = await load()
  }

  func deferDoesNotSeeLaterShadow(load: () async -> [String]) async {
    defer { locales = [] }
    let locales = await load()
    _ = locales
  }
}

@MainActor
final class SR9ResumeEvaluatorSwitch {
  var locales: [String] = []

  func initializeOrRefresh(useCached: Bool, load: () async -> [String]) async {
    switch useCached {
    case false:
      _ = await load()
      return
    case true:
      defer { self.locales = [] }
      locales.append("cached")
    }
    self.locales = []
  }

  func refresh(useCached: Bool, load: () async -> [String]) async {
    switch useCached {
    case false:
      _ = await load()
    case true:
      break
    }
    self.locales = []
  }

  func cleanupOnSuspendedExit(useCached: Bool, load: () async -> [String]) async {
    defer { self.locales = [] }
    switch useCached {
    case false:
      _ = await load()
      return
    case true:
      return
    }
  }
}

extension SR9ResumeEvaluatorSwitch {
  func refreshFromSuspendingSubject(isCached: () async -> Bool) async {
    switch await isCached() {
    case false:
      return
    case true:
      self.locales = []
    }
  }

  func refreshThroughFallthrough(useCached: Bool, load: () async -> [String]) async {
    switch useCached {
    case false:
      _ = await load()
      fallthrough
    case true:
      self.locales = []
    }
  }

  func refreshThroughCasePredicate(isCached: () async -> Bool) async {
    switch true {
    case true where await isCached():
      return
    default:
      self.locales = []
    }
  }
}

final class SR9SwitchBranchBindings {
  var locales: [String] = []
  func update(useCache: Bool, load: () async -> [String]) async {
    switch await load() as [String]? {
    case .some(var locales):
      locales = []
      _ = locales
    case .none:
      self.locales = []
    }
  }

  func updateAfterCaseBranch(useCache: Bool, refresh: Bool, load: () async -> [String]) async {
    switch useCache {
    case true:
      if refresh {
        _ = await load()
        break
      }
      self.locales = []
    case false:
      break
    }
    self.locales = []
  }
}

extension SR9SwitchBranchBindings {
  func updateWithAlternativePatterns(load: () async -> ([String]?, [String]?)) async {
    switch await load() {
    case (.some(var locales), _), (_, .some(var locales)):
      defer { locales = [] }
      _ = locales
    case (.none, .none):
      locales = []
    }
  }

  func updateAfterNestedSwitch(useCache: Bool, refresh: Bool, load: () async -> [String]) async {
    outer: switch useCache {
    case true:
      switch refresh {
      case true:
        _ = await load()
        break outer
      case false:
        break
      }
      self.locales = []
    case false:
      break
    }
    self.locales = []
  }

  func updateAfterLoopBreak(useCache: Bool, refresh: Bool, load: () async -> [String]) async {
    switch useCache {
    case true:
      while refresh {
        _ = await load()
        break
      }
      self.locales = []
    case false:
      break
    }
  }
}

@MainActor
final class ConditionalPatterns {
  var locales: [String] = []

  func ifPattern(load: () async -> ([String], Int)?) async {
    let result = await load()
    if case .some((var locales, _)) = result, !locales.isEmpty {
      locales = []
      _ = locales
      self.locales = []
    } else {
      locales = []
    }
    locales = []
  }

  func guardPattern(load: () async -> [String]?) async {
    let result = await load()
    guard case .some(var locales) = result else {
      locales = []
      return
    }
    locales = []
    _ = locales
    self.locales = []
  }

  func expressionPattern(load: () async -> [String]?) async {
    let result = await load()
    if case .some(locales) = result {
      locales = []
    }
  }
}
