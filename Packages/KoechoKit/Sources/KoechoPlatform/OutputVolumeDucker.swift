import AudioToolbox
import CoreAudio
import KoechoCore
import Observation
import os

@MainActor
public protocol VolumeDucking {
  func openPanel(voiceInputEnabled: Bool)
  func setVoiceInputEnabled(_ enabled: Bool)
  func restore()
  func finishRestoring() async
  func captureWillStart() async
  func captureDidStart()
  func captureWillStop()
}

@MainActor
final class OutputVolumeDuckerListenerRegistration {
  let objectID: AudioObjectID
  let address: AudioObjectPropertyAddress
  let queue: DispatchQueue
  let block: AudioObjectPropertyListenerBlock

  init(
    objectID: AudioObjectID,
    address: AudioObjectPropertyAddress,
    queue: DispatchQueue,
    block: @escaping AudioObjectPropertyListenerBlock
  ) {
    self.objectID = objectID
    self.address = address
    self.queue = queue
    self.block = block
  }
}

@MainActor @Observable
public final class OutputVolumeDucker: VolumeDucking {
  private struct RecoveredVolumes {
    let uid: String
    let mode: OutputVolumeMode
    let changes: DisconnectedOutputChanges

    var originals: OutputVolumeLowering.Volumes { changes.volumes.mapValues(\.original) }
  }

  private struct ReconnectSettlement {
    let deviceID: AudioDeviceID
    var timer: Task<Void, Never>?
    var captureStartedDuringWait = false
    var owner = AsyncOperationOwner()
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "OutputVolumeDucker")
  private static let bluetoothReconnectSettlingTime = Duration.milliseconds(500)
  private static let initialReconnectDelay = Duration.milliseconds(100)
  private static let maximumReconnectDelay = Duration.seconds(2)
  private let settings: VolumeDuckingSettings
  private let voiceInput: VoiceInputSettings
  @ObservationIgnored private let coreAudio: OutputVolumeDuckerCoreAudio
  @ObservationIgnored private var reconnectSettlements: [String: ReconnectSettlement] = [:]

  public private(set) var isDucked = false

  @ObservationIgnored private var isCapturing = false
  @ObservationIgnored private var keepsHeadsetVolume = false
  @ObservationIgnored private var keepsVolumeUntilPanelCloses = false
  @ObservationIgnored private var cancelMicrophoneObservation: (@MainActor () -> Void)?
  @ObservationIgnored private var lowerings: [AudioDeviceID: OutputVolumeLowering] = [:]
  @ObservationIgnored private var callVolumeRestorations:
    [AudioDeviceID: HeadsetCallVolumeRestoration] = [:]
  @ObservationIgnored private var disconnectedChanges: [String: [OutputVolumeMode: DisconnectedOutputChanges]] = [:]
  @ObservationIgnored private var deviceListListener: OutputVolumeDuckerListenerRegistration?
  @ObservationIgnored private var reconnectModeListeners:
    [AudioDeviceID: OutputVolumeDuckerListenerRegistration] = [:]
  @ObservationIgnored private var reconnectRetry: Task<Void, Never>?
  @ObservationIgnored private var reconnectRetryOwner = AsyncOperationOwner()
  @ObservationIgnored private var reconnectDelay: Duration?
  @ObservationIgnored private var defaultOutputDeviceListener:
    OutputVolumeDuckerListenerRegistration?

  public convenience init(settings: VolumeDuckingSettings, voiceInput: VoiceInputSettings) {
    self.init(settings: settings, voiceInput: voiceInput, coreAudio: .live)
  }

  init(
    settings: VolumeDuckingSettings, voiceInput: VoiceInputSettings,
    coreAudio: OutputVolumeDuckerCoreAudio
  ) {
    self.settings = settings
    self.voiceInput = voiceInput
    self.coreAudio = coreAudio
  }

  isolated deinit {
    cancelMicrophoneObservation?()
    removeOutputDeviceListener()
    reconnectRetry?.cancel()
    for settlement in reconnectSettlements.values { settlement.timer?.cancel() }
    if let deviceListListener { coreAudio.removePropertyListener(deviceListListener) }
    for listener in reconnectModeListeners.values { coreAudio.removePropertyListener(listener) }
    for lowering in lowerings.values where !lowering.isRestored { lowering.restoreImmediately() }
  }

  public func openPanel(voiceInputEnabled: Bool = true) {
    if settings.isVolumeDuckingEnabled { keepVolumeForMicrophoneUseIfNeeded() }
    setVoiceInputEnabled(voiceInputEnabled)
  }

  public func setVoiceInputEnabled(_ enabled: Bool) {
    if enabled {
      startDucking()
    } else {
      stopDucking()
    }
  }

  private func startDucking() {
    guard settings.isVolumeDuckingEnabled, !isDucked else { return }

    installOutputDeviceListener()
    isDucked = true
    handleOutputDeviceChanged()
    if settings.keepsVolumeWhileMicrophoneInUse {
      cancelMicrophoneObservation = coreAudio.observeMicrophoneUsage { [weak self] in
        guard let self, isDucked else { return }
        keepVolumeForMicrophoneUseIfNeeded()
      }
    }
  }

  public func restore() {
    stopDucking()
    keepsVolumeUntilPanelCloses = false
    isCapturing = false
  }

  private func stopDucking() {
    guard isDucked else { return }

    cancelMicrophoneObservation?()
    cancelMicrophoneObservation = nil
    removeOutputDeviceListener()
    isDucked = false
    rememberDisconnectedDevices()
    for lowering in lowerings.values { lowering.restore() }
    restoreReconnectedDevices()
  }

  public func finishRestoring() async {
    let transitions = lowerings.values.filter { !$0.isRestored }.compactMap(\.transition)
    guard !transitions.isEmpty else { return }
    let restoration = Task { for transition in transitions { await transition.value } }
    if case .timedOut = await TaskTimeout.wait(restoration, seconds: 3) {
      logger.warning("Timed out waiting for output volume restoration")
    }
  }

  public func captureWillStart() async {
    rememberDisconnectedDevices()
    if isDucked { keepVolumeForMicrophoneUseIfNeeded() }
    if isDucked, !keepsVolumeUntilPanelCloses, let deviceID = coreAudio.defaultOutputDeviceID() {
      if let effect = effect(on: deviceID), !keepsHeadsetVolume {
        lowerings[deviceID]?.change(to: effect)
      } else {
        lowerDefaultOutput()
      }
    }
    for lowering in lowerings.values { await lowering.captureWillStart() }
  }

  public func captureDidStart() {
    rememberDisconnectedDevices()
    isCapturing = true
    for (uid, settlement) in reconnectSettlements where settlement.timer != nil {
      reconnectSettlements[uid]?.captureStartedDuringWait = true
    }
    for lowering in lowerings.values { lowering.captureDidStart() }
  }

  public func captureWillStop() {
    rememberDisconnectedDevices()
    isCapturing = false
    for lowering in lowerings.values { lowering.captureWillStop() }
  }

  func handleOutputDeviceChanged() {
    rememberDisconnectedDevices()
    if isDucked {
      keepVolumeForMicrophoneUseIfNeeded()
      let current = coreAudio.defaultOutputDeviceID()
      for (deviceID, lowering) in lowerings where deviceID != current { lowering.restore() }
      lowerDefaultOutput()
    }
    restoreReconnectedDevices()
  }

  private func rememberDisconnectedDevices() {
    for (deviceID, lowering) in lowerings {
      guard let uid = lowering.deviceUID, coreAudio.deviceIDForUID(uid) != deviceID else { continue }
      let changes = lowering.disconnect()
      for (mode, change) in changes { remember(change, mode: mode, uid: uid) }
      lowerings[deviceID] = nil
    }
    for (deviceID, restoration) in callVolumeRestorations {
      guard let uid = restoration.deviceUID, coreAudio.deviceIDForUID(uid) != deviceID else { continue }
      remember(restoration.disconnectedChanges, mode: .main, uid: uid)
      callVolumeRestorations[deviceID] = nil
    }
  }

  private func remember(_ changes: DisconnectedOutputChanges, mode: OutputVolumeMode, uid: String) {
    guard !changes.isEmpty else { return }
    disconnectedChanges[uid, default: [:]][mode, default: .init()].merge(changes)
  }

  private func restoreReconnectedDevices() {
    var pendingDeviceIDs: Set<AudioDeviceID> = []
    for uid in Array(disconnectedChanges.keys) {
      guard let deviceID = coreAudio.deviceIDForUID(uid) else { continue }
      _ = recoverChanges(uid: uid, deviceID: deviceID, resumingDucking: false)
      guard disconnectedChanges[uid] != nil else { continue }
      pendingDeviceIDs.insert(deviceID)
      observeReconnectMode(deviceID)
    }
    for (uid, settlement) in reconnectSettlements
    where disconnectedChanges[uid] == nil || coreAudio.deviceIDForUID(uid) != settlement.deviceID {
      settlement.timer?.cancel()
      reconnectSettlements[uid] = nil
    }
    for (deviceID, listener) in reconnectModeListeners where !pendingDeviceIDs.contains(deviceID) {
      coreAudio.removePropertyListener(listener)
      reconnectModeListeners[deviceID] = nil
    }
    if pendingDeviceIDs.isEmpty {
      reconnectRetry?.cancel()
      reconnectRetry = nil
      reconnectRetryOwner.invalidate()
      reconnectDelay = nil
      return
    }
    guard reconnectRetry == nil else { return }
    let sleep = coreAudio.sleep
    let delay = reconnectDelay ?? Self.initialReconnectDelay
    let token = reconnectRetryOwner.begin()
    reconnectRetry = Task { [weak self] in
      do { try await sleep(delay) } catch { return }
      guard let self else { return }
      reconnectRetryOwner.applyIfCurrent(token) {
        reconnectRetry = nil
        reconnectDelay = reconnectDelay == nil
          ? Self.initialReconnectDelay : min(delay * 2, Self.maximumReconnectDelay)
        retryReconnectedDevices(matchingCurrentModeOnly: true)
      }
    }
  }

  private func retryReconnectedDevices(matchingCurrentModeOnly: Bool) {
    if shouldResumeDuckingAfterReconnect(matchingCurrentModeOnly: matchingCurrentModeOnly) {
      keepVolumeForMicrophoneUseIfNeeded()
      lowerDefaultOutput()
    }
    restoreReconnectedDevices()
  }

  private func shouldResumeDuckingAfterReconnect(matchingCurrentModeOnly: Bool) -> Bool {
    guard isDucked, let deviceID = coreAudio.defaultOutputDeviceID(), lowerings[deviceID] == nil,
      let uid = coreAudio.deviceUID(deviceID), let pending = disconnectedChanges[uid]
    else { return false }
    guard matchingCurrentModeOnly else { return true }
    let volumes = coreAudio.outputVolumes(of: deviceID)
    return volumes.isEmpty || pending[mode(of: volumes)] != nil
  }

  private func bluetoothReconnectIsSettled(uid: String, deviceID: AudioDeviceID) -> Bool {
    guard coreAudio.isBluetoothOutput(deviceID) else { return true }
    if let current = reconnectSettlements[uid], current.deviceID == deviceID {
      return current.timer == nil
    }
    reconnectSettlements[uid]?.timer?.cancel()
    let sleep = coreAudio.sleep
    var settlement = ReconnectSettlement(deviceID: deviceID)
    let token = settlement.owner.begin()
    settlement.timer = Task { [weak self] in
      do { try await sleep(Self.bluetoothReconnectSettlingTime) } catch { return }
      guard let self, coreAudio.deviceIDForUID(uid) == deviceID else { return }
      reconnectSettlements[uid]?.owner.applyIfCurrent(token) {
        reconnectSettlements[uid]?.timer = nil
        if coreAudio.defaultOutputDeviceID() == deviceID,
          shouldResumeDuckingAfterReconnect(matchingCurrentModeOnly: false)
        {
          keepVolumeForMicrophoneUseIfNeeded()
          lowerDefaultOutput(
            captureStartedDuringReconnect: reconnectSettlements[uid]?.captureStartedDuringWait == true)
        }
        restoreReconnectedDevices()
      }
    }
    reconnectSettlements[uid] = settlement
    return false
  }

  private func recoverChanges(
    uid: String, deviceID: AudioDeviceID, resumingDucking: Bool
  ) -> RecoveredVolumes? {
    guard disconnectedChanges[uid] != nil, bluetoothReconnectIsSettled(uid: uid, deviceID: deviceID)
    else { return nil }
    let current = coreAudio.outputVolumes(of: deviceID)
    guard !current.isEmpty else { return nil }
    let mode = mode(of: current)
    guard var changes = disconnectedChanges[uid]?[mode] else { return nil }
    if changes.shouldUnmute {
      if mode == .main && coreAudio.isBluetoothOutput(deviceID) {
        let restoration = callVolumeRestoration(for: deviceID)
        restoration.wait(toRestore: [:], disconnectedChanges: .init(shouldUnmute: true))
        if !resumingDucking { restoration.applyWithMainOutputVolume() }
        changes.shouldUnmute = false
      } else if let isMuted = coreAudio.readOutputMute(deviceID),
        !isMuted || (coreAudio.setMute(false, deviceID) == noErr
          && coreAudio.readOutputMute(deviceID) == false)
      {
        changes.shouldUnmute = false
      }
    }
    let hasChannelAtLastWrite = mode == .channels && changes.volumes.contains { element, change in
      current[element].map { abs($0 - change.written) < 0.001 } == true
    }
    var recovered = DisconnectedOutputChanges()
    for (element, change) in changes.volumes {
      guard let volume = current[element] else { continue }
      let matchesPreviousFade = hasChannelAtLastWrite && change.matchesPreviousFadeStep(volume)
      if change.stillMatches(volume) || matchesPreviousFade {
        if resumingDucking {
          recovered.volumes[element] = change
        } else if !restoreReconnectedVolume(change.original, deviceID: deviceID, element: element) {
          if matchesPreviousFade {
            changes.volumes[element] = .init(
              original: change.original, written: change.written, observed: volume,
              previousFadeStep: nil)
          }
          continue
        }
      }
      changes.volumes[element] = nil
    }
    disconnectedChanges[uid]?[mode] = changes.isEmpty ? nil : changes
    if disconnectedChanges[uid]?.isEmpty == true { disconnectedChanges[uid] = nil }
    return recovered.isEmpty ? nil : RecoveredVolumes(uid: uid, mode: mode, changes: recovered)
  }

  private func restoreReconnectedVolume(
    _ target: Float, deviceID: AudioDeviceID, element: AudioObjectPropertyElement
  ) -> Bool {
    if coreAudio.isBluetoothOutput(deviceID) {
      return coreAudio.restoreOutputVolume(target, deviceID: deviceID, element: element)
    }
    return coreAudio.setOutputVolume(target, deviceID, element) == noErr
  }

  private func mode(of volumes: OutputVolumeLowering.Volumes) -> OutputVolumeMode {
    volumes[kAudioObjectPropertyElementMain] == nil ? .channels : .main
  }

  private func observeReconnectMode(_ deviceID: AudioDeviceID) {
    guard reconnectModeListeners[deviceID] == nil else { return }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: deviceID,
      address: AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertySelectorWildcard,
        mScope: kAudioObjectPropertyScopeWildcard,
        mElement: kAudioObjectPropertyElementWildcard),
      queue: .main
    ) { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.restoreReconnectedDevices() }
    }
    reconnectModeListeners[deviceID] = listener
    coreAudio.addPropertyListener(listener)
  }

  private func observeDeviceList() {
    guard deviceListListener == nil else { return }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: AudioObjectID(kAudioObjectSystemObject),
      address: AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain),
      queue: .main
    ) { [weak self] _, _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        rememberDisconnectedDevices()
        retryReconnectedDevices(matchingCurrentModeOnly: false)
      }
    }
    deviceListListener = listener
    coreAudio.addPropertyListener(listener)
  }

  private func keepVolumeForMicrophoneUseIfNeeded() {
    guard !keepsVolumeUntilPanelCloses, settings.keepsVolumeWhileMicrophoneInUse,
      coreAudio.isMicrophoneActiveInAnotherProcess()
    else { return }

    keepsVolumeUntilPanelCloses = true
    for lowering in lowerings.values { lowering.restore() }
  }

  private func lowerDefaultOutput(captureStartedDuringReconnect: Bool = false) {
    guard !keepsVolumeUntilPanelCloses else { return }
    lowerings = lowerings.filter { $0.value.tracksDisconnection }
    guard let deviceID = coreAudio.defaultOutputDeviceID() else {
      logger.info("No default output device")
      return
    }
    let existing = lowerings[deviceID].flatMap { $0.isRestored ? nil : $0 }
    guard let effect = effect(on: deviceID) else {
      keepsHeadsetVolume = true
      existing?.restore()
      return
    }
    keepsHeadsetVolume = false
    if effect != .lower, existing == nil, isCapturing, !captureStartedDuringReconnect {
      return
    }
    let reconnecting: RecoveredVolumes?
    if existing == nil, let uid = coreAudio.deviceUID(deviceID), disconnectedChanges[uid] != nil {
      guard bluetoothReconnectIsSettled(uid: uid, deviceID: deviceID) else { return }
      let current = coreAudio.outputVolumes(of: deviceID)
      let pending = disconnectedChanges[uid]?[mode(of: current)]
      let wasMutedByKoecho = pending?.shouldUnmute == true
      if effect != .lower, coreAudio.isMuted(deviceID), !wasMutedByKoecho { return }
      reconnecting = recoverChanges(uid: uid, deviceID: deviceID, resumingDucking: true)
    } else {
      let ownsCallMute = coreAudio.supportsMainOutputVolume(deviceID)
        && callVolumeRestorations[deviceID]?.ownsMute == true
      if effect != .lower, existing == nil, coreAudio.isMuted(deviceID), !ownsCallMute { return }
      reconnecting = nil
    }
    let callVolumeRestoration = callVolumeRestoration(for: deviceID)
    guard
      let lowering = existing
        ?? OutputVolumeLowering(
          deviceID: deviceID, coreAudio: coreAudio, callVolumeRestoration: callVolumeRestoration,
          reconnectingVolumes: reconnecting?.originals ?? [:],
          recoverCallVolumes: { [weak self] resumingDucking in
            guard let self, let uid = coreAudio.deviceUID(deviceID) else { return [:] }
            return recoverChanges(uid: uid, deviceID: deviceID, resumingDucking: resumingDucking)?
              .originals ?? [:]
          })
    else {
      if let reconnecting {
        remember(reconnecting.changes, mode: reconnecting.mode, uid: reconnecting.uid)
      }
      logger.info("Output device does not support volume control")
      return
    }
    lowerings[deviceID] = lowering
    if lowering.deviceUID != nil { observeDeviceList() }
    lowering.lower(to: settings.volumeDuckingLevel, effect: effect)
    if isCapturing { lowering.captureDidStart() }
  }

  private func callVolumeRestoration(for deviceID: AudioDeviceID) -> HeadsetCallVolumeRestoration {
    if let restoration = callVolumeRestorations[deviceID] { return restoration }
    let restoration = HeadsetCallVolumeRestoration(deviceID: deviceID, coreAudio: coreAudio)
    callVolumeRestorations[deviceID] = restoration
    return restoration
  }

  private func effect(on deviceID: AudioDeviceID) -> OutputVolumeLowering.Effect? {
    guard coreAudio.isHeadsetWithMicrophone(deviceID, voiceInput.audioInputDeviceUID) else {
      return .lower
    }
    return switch settings.headsetDucking {
    case .keep: nil
    case .mute: .muteThroughHeadsetSwitch
    case .lower: .lowerThroughHeadsetSwitch
    }
  }

  private func installOutputDeviceListener() {
    guard defaultOutputDeviceListener == nil else { return }

    let address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { @MainActor [weak self] in
        self?.handleOutputDeviceChanged()
      }
    }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: AudioObjectID(kAudioObjectSystemObject),
      address: address,
      queue: .main,
      block: block
    )
    defaultOutputDeviceListener = listener
    coreAudio.addPropertyListener(listener)
  }

  private func removeOutputDeviceListener() {
    guard let listener = defaultOutputDeviceListener else { return }
    coreAudio.removePropertyListener(listener)
    defaultOutputDeviceListener = nil
  }
}
