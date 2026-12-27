import Foundation
import ImageIO

/// Gemma 4 E2B, fine-tuned for this one question: which of these controls does the request mean?
/// Runs on the Neural Engine through Google's LiteRT-LM (its C interface: github.com/google-ai-edge/LiteRT-LM, c/engine.h).
final class LocalModel {
    static let file = "gemma-4-E2B-skyfall_coreai_4k.litertlm"
    /// Each control gets one letter; "n" would be read as the start of "none".
    static let letters = (Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ") + Array("abcdefghijklmopqrstuvwxyz")).map(String.init)

    private typealias Handle = UnsafeMutableRawPointer
    private typealias Out = UnsafeMutablePointer<UnsafeMutableRawPointer?>
    private let library: UnsafeMutableRawPointer
    private var engine: Handle?

    /// `folder` holds the model, and Google's two libraries in runtime/.
    init(folder: URL) throws {
        let talk = Silence()
        defer { talk.end() }
        let runtime = folder.appendingPathComponent("runtime")
        guard let library = dlopen(runtime.appendingPathComponent("liblitert-lm.dylib").path, RTLD_NOW) else {
            throw Failure(text: "ask needs the model's libraries: run deskqa-model (\(dlerror().map { String(cString: $0) } ?? "not found"))")
        }
        self.library = library
        let quiet: @convention(c) (Int32) -> Int32 = try function("litert_lm_set_min_log_level")
        _ = quiet(3)
        let create: @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Out) -> Int32 = try function("litert_lm_engine_settings_create")
        var settings: Handle?
        try check(create(folder.appendingPathComponent(Self.file).path, "npu", "gpu", nil, &settings))
        defer { release("litert_lm_engine_settings_delete", settings) }
        // Without a folder of its own it would compile the model again in every process.
        let cache = folder.appendingPathComponent("litert-cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        for (name, path) in [("litert_lm_engine_settings_set_litert_dispatch_lib_dir", runtime.path), ("litert_lm_engine_settings_set_cache_dir", cache.path)] {
            let set: @convention(c) (Handle?, UnsafePointer<CChar>) -> Int32 = try function(name)
            try check(set(settings, path))
        }
        let limit: @convention(c) (Handle?, Int32) -> Int32 = try function("litert_lm_engine_settings_set_max_num_tokens")
        try check(limit(settings, 4096))
        let start: @convention(c) (Handle?, Out) -> Int32 = try function("litert_lm_engine_create")
        try check(start(settings, &engine))
    }

    deinit { release("litert_lm_engine_delete", engine) }   // the library stays: its threads may still be ending

    static let folder = URL.applicationSupportDirectory.appendingPathComponent("deskqa")
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path) }

    /// An app chooses its labels. They must not end the list or speak to the model in its own marks.
    static func harmless(_ text: String) -> String {
        let marks: [Character: Character] = ["<": "‹", ">": "›", "|": "¦", "\"": "'"]
        return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").map { marks[$0] ?? $0 })
    }

    /// The position of the control the request means; nil for none of them. At most 51 at a time.
    func choose(_ task: String, among controls: [Element]) throws -> Int? {
        let talk = Silence()
        defer { talk.end() }
        precondition(controls.count <= Self.letters.count)
        // The model was trained on exactly these words and this layout.
        let list = zip(Self.letters, controls).map { "\($0) \($1.role) \"\(Self.harmless($1.label).prefix(80))\"" }.joined(separator: "\n")
        let question = """
            <|turn>system
            You pick the UI element for the next step of a task. Elements of the frontmost screen, one per line as id role "label":
            \(list)
            If no listed element fits the task, answer none.
            Reply with only the element id (a single letter), or none.<turn|>
            <|turn>user

            """
        var config: Handle?, session: Handle?
        let makeConfig: @convention(c) (Out) -> Int32 = try function("litert_lm_session_config_create")
        try check(makeConfig(&config))
        defer { release("litert_lm_session_config_delete", config) }
        let template: @convention(c) (Handle?, Bool) -> Int32 = try function("litert_lm_session_config_set_apply_prompt_template")
        try check(template(config, false))
        let open: @convention(c) (Handle?, Handle?, Out) -> Int32 = try function("litert_lm_engine_create_session")
        try check(open(engine, config, &session))
        defer { release("litert_lm_session_delete", session) }
        for text in [question, "\(Self.harmless(task))<turn|>\n<|turn>model\n"] { try read(text, in: session) }

        let scores = try score(Self.letters.prefix(controls.count) + ["none"], in: session)
        guard scores.count == controls.count + 1, let best = scores.indices.max(by: { scores[$0] < scores[$1] }) else {
            throw Failure(text: "the local model gave no answer")
        }
        return best == controls.count ? nil : best
    }

    /// Where in the picture this is, from 0 to 1 each way from the top left. Nil when the model says it is not there.
    func point(to target: String, in picture: CGImage) throws -> CGPoint? {
        let quiet = Silence()
        defer { quiet.end() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deskqa-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let out = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil) else { throw Failure(text: "could not write a picture for the model") }
        CGImageDestinationAddImage(out, picture, [kCGImageDestinationImageMaxPixelSize: 1440, kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw Failure(text: "could not write a picture for the model") }

        typealias Make = @convention(c) (Out) -> Int32
        typealias Give = @convention(c) (Handle?, Handle?) -> Int32
        typealias Number = @convention(c) (Handle?, Int32) -> Int32
        var sampler: Handle?, thinking: Handle?, session: Handle?, config: Handle?, talk: Handle?, extra: Handle?, answer: Handle?
        defer {
            for (name, handle) in [
                ("json_response", answer), ("conversation_optional_args", extra), ("conversation", talk), ("conversation_config", config),
                ("session_config", session), ("thinking_config", thinking), ("sampler_params", sampler),
            ] { release("litert_lm_\(name)_delete", handle) }
        }
        let makeSampler: @convention(c) (Int32, Out) -> Int32 = try function("litert_lm_sampler_params_create")
        try check(makeSampler(3, &sampler))   // always the likeliest word, so the same picture gives the same place
        try check((function("litert_lm_thinking_config_create") as Make)(&thinking))
        try check((function("litert_lm_thinking_config_set_enable_thinking") as @convention(c) (Handle?, Bool) -> Int32)(thinking, false))
        try check((function("litert_lm_session_config_create") as Make)(&session))
        try check((function("litert_lm_session_config_set_sampler_params") as Give)(session, sampler))
        try check((function("litert_lm_session_config_set_max_output_tokens") as Number)(session, 40))
        try check((function("litert_lm_conversation_config_create") as Make)(&config))
        try check((function("litert_lm_conversation_config_set_session_config") as Give)(config, session))
        try check((function("litert_lm_conversation_config_set_thinking_config") as Give)(config, thinking))
        try check((function("litert_lm_conversation_create") as @convention(c) (Handle?, Handle?, Out) -> Int32)(engine, config, &talk))
        // The model was trained on exactly this question.
        let message: [String: Any] = ["role": "user", "content": [["type": "image", "path": file.path], ["type": "text", "text": "Point to the \(Self.harmless(target))."]]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        try check((function("litert_lm_conversation_optional_args_create") as Make)(&extra))
        try check((function("litert_lm_conversation_optional_args_set_max_output_tokens") as Number)(extra, 40))
        try check((function("litert_lm_conversation_send_message") as @convention(c) (Handle?, UnsafePointer<CChar>, UnsafePointer<CChar>?, Handle?, Out) -> Int32)(talk, json, "{}", extra, &answer))
        var text: UnsafePointer<CChar>?
        try check((function("litert_lm_json_response_get_string") as @convention(c) (Handle?, UnsafeMutablePointer<UnsafePointer<CChar>?>) -> Int32)(answer, &text))
        let said = text.map { String(cString: $0) } ?? ""
        // The answer holds [down, across] on a grid of 1000.
        guard let place = said.firstMatch(of: /\[\s*(\d+)\s*,\s*(\d+)/), let down = Int(place.1), let across = Int(place.2), down <= 1000, across <= 1000 else { return nil }
        return CGPoint(x: Double(across) / 1000, y: Double(down) / 1000)
    }

    private func read(_ text: String, in session: Handle?) throws {
        let make: @convention(c) (Int32, UnsafeRawPointer?, Int, Out) -> Int32 = try function("litert_lm_input_data_create")
        var input: Handle?
        let bytes = Array(text.utf8)
        try check(bytes.withUnsafeBytes { make(0, $0.baseAddress, bytes.count, &input) })   // 0: text
        defer { release("litert_lm_input_data_delete", input) }
        let prefill: @convention(c) (Handle?, Out, Int) -> Int32 = try function("litert_lm_session_run_prefill")
        try check(prefill(session, &input, 1))
    }

    /// How likely each answer is, all from one step of the model.
    private func score(_ answers: [String], in session: Handle?) throws -> [Float] {
        let run: @convention(c) (Handle?, UnsafePointer<UnsafePointer<CChar>?>, Int, Bool, Out) -> Int32 = try function("litert_lm_session_run_text_scoring")
        let texts = answers.map { strdup($0) }
        defer { texts.forEach { free($0) } }
        var responses: Handle?
        try check(run(session, texts.map { UnsafePointer($0) }, texts.count, false, &responses))
        defer { release("litert_lm_responses_delete", responses) }
        let get: @convention(c) (Handle?, Int, UnsafeMutablePointer<Float>) -> Int32 = try function("litert_lm_responses_get_score_at")
        return try answers.indices.map { index in
            var score: Float = 0
            try check(get(responses, index, &score))
            return score
        }
    }

    private func function<T>(_ name: String) throws -> T {
        guard let address = dlsym(library, name) else { throw Failure(text: "the model's library has no \(name); run deskqa-model") }
        return unsafeBitCast(address, to: T.self)
    }

    private func release(_ name: String, _ handle: Handle?) {
        guard let handle, let address = dlsym(library, name) else { return }
        unsafeBitCast(address, to: (@convention(c) (Handle) -> Void).self)(handle)
    }

    private func check(_ status: Int32) throws {
        guard status != 0 else { return }
        let last: (@convention(c) () -> UnsafePointer<CChar>?)? = try? function("litert_lm_get_last_error_message")
        throw Failure(text: "the local model failed (\(status)): \(last?().map { String(cString: $0) } ?? "no reason given")")
    }
}

/// The model's libraries write warnings to stderr that mean nothing to a user. Their errors come back as answers.
private struct Silence {
    private let kept = dup(STDERR_FILENO)
    init() {
        let nowhere = open("/dev/null", O_WRONLY)
        dup2(nowhere, STDERR_FILENO)
        close(nowhere)
    }
    func end() {
        dup2(kept, STDERR_FILENO)
        close(kept)
    }
}
