func monitorAudio() {
  engine.inputNode.installTap(onBus: bus, bufferSize: frames, format: format, block: update)
  let tap = engine.inputNode.installTap
  let note = "installTap"
  uninstallTap()
}
