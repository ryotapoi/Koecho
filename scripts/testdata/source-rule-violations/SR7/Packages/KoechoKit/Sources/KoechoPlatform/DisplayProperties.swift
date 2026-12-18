struct DisplayProperties {
  var errorMessage = "Missing destination"
  var voiceEngineStatus: String?
  var voiceInputNotice: String?
  var downloadError: String?
  var downloadErrorDetail: String?
  var internalDetail = "Connection issue"

  mutating func update(detail: String) {
    voiceEngineStatus = "Waiting"
    self.voiceInputNotice = "Notice: \(detail)"
    downloadError = "Download failed: \(detail)"
    self.downloadErrorDetail = #"Download failed"#
    errorMessage = nil
    errorMessage = detail
    downloadErrorDetail = makeDetail(detail)
    internalDetail = "Unexpected: \(detail)"
    let voiceInputNotice = "Local data"
    if self.voiceInputNotice == "Waiting" {}
  }
}
