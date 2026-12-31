import AVFoundation
import Speech

extension Store {
  func resetAudio() {
    practice = UUID()
    recognition?.cancel()
    recognition = nil
    timer?.invalidate()
    recorder?.stop()
    player?.stop()
    synth.stopSpeaking(at: .immediate)
    if let clip { try? FileManager.default.removeItem(at: clip) }
    clip = nil
    feedback = ""
    busy = false
    recording = false
    hasClip = false
  }
  func replay() {
    guard let clip else { return }
    synth.stopSpeaking(at: .immediate)
    player = try? AVAudioPlayer(contentsOf: clip)
    if player?.play() != true { feedback = "无法回放录音" }
  }
  func record() {
    if recording {
      finish()
      return
    }
    guard !busy else { return }
    resetAudio()
    busy = true
    let id = practice
    feedback = "等待麦克风…"
    Task { [self] in
      do {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
          throw Problem("请在系统设置 → 隐私与安全性中允许麦克风。")
        }
        guard practice == id else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shici-\(id).wav")
        clip = file
        recorder = try AVAudioRecorder(
          url: file,
          settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
          ])
        guard recorder?.record() == true else { throw Problem("录音失败，请检查输入设备。") }
        recording = true
        feedback = "正在听，请读完后点停止。"
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
          Task { @MainActor in if self?.practice == id { self?.finish() } }
        }
      } catch {
        if practice == id {
          busy = false
          feedback = error.localizedDescription
        }
      }
    }
  }
  func finish() {
    guard recording, let clip else { return }
    timer?.invalidate()
    recorder?.stop()
    recording = false
    hasClip = true
    feedback = "正在分析…"
    let id = practice
    let lang = accent
    if prefs.bool(forKey: "azure") {
      Task {
        do {
          let result = try await score(clip, lang)
          if practice == id {
            feedback = result
            busy = false
          }
        } catch {
          if practice == id {
            feedback = error.localizedDescription
            busy = false
          }
        }
      }
      return
    }
    SFSpeechRecognizer.requestAuthorization { [weak self] auth in
      Task { @MainActor [weak self] in
        guard let self, self.practice == id else { return }
        guard auth == .authorized,
          let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang)),
          recognizer.supportsOnDeviceRecognition
        else {
          self.busy = false
          self.feedback = "本机识别不可用，请检查语音识别权限及英语听写语言包。"
          return
        }
        let req = SFSpeechURLRecognitionRequest(url: clip)
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = false
        self.recognition = recognizer.recognitionTask(with: req) { result, error in
          Task { @MainActor in
            guard self.practice == id, self.busy else { return }
            if let result, result.isFinal {
              let heard = result.bestTranscription.formattedString
              func normalize(_ t: String) -> String {
                t.lowercased().filter { $0.isLetter || $0.isNumber }
              }
              self.feedback =
                normalize(heard) == normalize(self.word)
                ? "听到「\(heard)」，与目标一致。仅检查辨识度。" : "听到「\(heard)」，与目标不同，请对照示范再试。"
            } else if error != nil {
              self.feedback = "没听清，请重试或检查英语听写语言包。"
            } else {
              return
            }
            self.busy = false
            self.recognition = nil
          }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
          if self.practice == id && self.busy {
            self.recognition?.cancel()
            self.busy = false
            self.feedback = "识别超时，请重试。"
          }
        }
      }
    }
  }
  func score(_ file: URL, _ lang: String) async throws -> String {
    let region = prefs.string(forKey: "region") ?? ""
    let key = try secret("azure")
    guard !key.isEmpty, region.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil,
      let url = URL(
        string:
          "https://\(region).stt.speech.microsoft.com/speech/recognition/conversation/cognitiveservices/v1?language=\(lang)&format=detailed"
      )
    else { throw Problem("请先配置 Azure Speech 地区和密钥。") }
    let cfg: [String: Any] = [
      "ReferenceText": word, "GradingSystem": "HundredMark", "Granularity": "Phoneme",
      "Dimension": "Comprehensive", "PhonemeAlphabet": "IPA",
    ]
    var r = URLRequest(url: url, timeoutInterval: 25)
    r.httpMethod = "POST"
    r.httpBody = try Data(contentsOf: file)
    r.setValue("audio/wav; codecs=audio/pcm; samplerate=16000", forHTTPHeaderField: "Content-Type")
    r.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
    r.setValue(
      try JSONSerialization.data(withJSONObject: cfg).base64EncodedString(),
      forHTTPHeaderField: "Pronunciation-Assessment")
    let json = try await requestJSON(r)
    typealias Row = [String: Any]
    guard let top = (json["NBest"] as? [Row])?.first else { throw Problem("未检测到清晰发音，请重试。") }
    func accuracy(_ row: Row) -> Double? {
      ((row["PronunciationAssessment"] as? Row) ?? row)["AccuracyScore"] as? Double
    }
    guard let n = accuracy(top) else { throw Problem("未返回发音分数。") }
    let sounds = ((top["Words"] as? [Row]) ?? []).flatMap { $0["Phonemes"] as? [Row] ?? [] }
      .compactMap { p -> String? in
        guard let a = accuracy(p), a < 75, let symbol = p["Phoneme"] as? String else { return nil }
        return "/\(symbol)/ \(Int(a))"
      }
    return "准确度 \(Int(n.rounded())) / 100"
      + (sounds.isEmpty ? "" : " · 建议练习 " + sounds.prefix(4).joined(separator: "、"))
  }
}
