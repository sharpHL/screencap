import Foundation

public enum ModelProvider: String, Sendable, Equatable {
  case openRouter = "OpenRouter"
  case gemini = "Gemini"
  case vertexExpress = "Vertex AI (Gemini)"
  case openAI = "OpenAI"

  public static func detect(key: String) -> ModelProvider {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("AIza") { return .gemini }
    if trimmed.hasPrefix("AQ.") { return .vertexExpress }
    if trimmed.hasPrefix("sk-"), !trimmed.hasPrefix("sk-or-") { return .openAI }
    return .openRouter
  }
}

enum DirectProviderModels {
  static var geminiDecider: String {
    ProcessInfo.processInfo.environment["SCREENCAP_GEMINI_DECIDER_MODEL"] ?? "gemini-2.5-flash-lite"
  }

  static var geminiWriter: String {
    ProcessInfo.processInfo.environment["SCREENCAP_GEMINI_WRITER_MODEL"] ?? "gemini-2.5-flash"
  }

  static var openAIDecider: String {
    ProcessInfo.processInfo.environment["SCREENCAP_OPENAI_DECIDER_MODEL"] ?? "gpt-4o-mini"
  }

  static var openAIWriter: String {
    ProcessInfo.processInfo.environment["SCREENCAP_OPENAI_WRITER_MODEL"] ?? "gpt-4o-mini"
  }
}

enum DirectDecisionCodec {
  static func instructionText(questions: [(key: String, question: DecisionQuestion)]) -> String {
    var lines: [String] = [
      "Answer each question below based strictly on the provided context and screenshots.",
      "Return a JSON object whose top-level keys match the question keys exactly.",
      "",
    ]
    for (key, question) in questions {
      switch question {
      case .noul(let instructions):
        lines.append("Question key \"\(key)\" (yes/no probability from 0.0 to 1.0):")
        lines.append(instructions)
      case .choice(let instructions, let options):
        lines.append("Question key \"\(key)\" (choose exactly one option key and give confidence 0.0 to 1.0):")
        lines.append(instructions)
        for option in options {
          lines.append("  - \"\(option.key)\": \(option.criterion)")
        }
      }
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  static func openAISchema(questions: [(key: String, question: DecisionQuestion)]) -> JSONValue {
    let properties: [(String, JSONValue)] = questions.map { key, question in
      switch question {
      case .noul:
        return (
          key,
          .object([
            ("type", .string("object")),
            ("properties", .object([("probability", .object([("type", .string("number"))]))])),
            ("required", .array([.string("probability")])),
            ("additionalProperties", .bool(false)),
          ])
        )
      case .choice(_, let options):
        return (
          key,
          .object([
            ("type", .string("object")),
            (
              "properties",
              .object([
                ("choice", .object([("type", .string("string")), ("enum", .array(options.map { .string($0.key) }))])),
                ("probability", .object([("type", .string("number"))])),
              ])
            ),
            ("required", .array([.string("choice"), .string("probability")])),
            ("additionalProperties", .bool(false)),
          ])
        )
      }
    }
    return .object([
      ("type", .string("object")),
      ("properties", .object(properties)),
      ("required", .array(questions.map { .string($0.key) })),
      ("additionalProperties", .bool(false)),
    ])
  }

  static func geminiSchema(questions: [(key: String, question: DecisionQuestion)]) -> JSONValue {
    let properties: [(String, JSONValue)] = questions.map { key, question in
      switch question {
      case .noul:
        return (
          key,
          .object([
            ("type", .string("OBJECT")),
            ("properties", .object([("probability", .object([("type", .string("NUMBER"))]))])),
            ("required", .array([.string("probability")])),
          ])
        )
      case .choice(_, let options):
        return (
          key,
          .object([
            ("type", .string("OBJECT")),
            (
              "properties",
              .object([
                ("choice", .object([("type", .string("STRING")), ("enum", .array(options.map { .string($0.key) }))])),
                ("probability", .object([("type", .string("NUMBER"))])),
              ])
            ),
            ("required", .array([.string("choice"), .string("probability")])),
          ])
        )
      }
    }
    return .object([
      ("type", .string("OBJECT")),
      ("properties", .object(properties)),
      ("required", .array(questions.map { .string($0.key) })),
    ])
  }

  static func parseAnswers(
    from object: [String: Any],
    questions: [(key: String, question: DecisionQuestion)]
  ) throws -> [String: DecisionAnswer] {
    var parsed: [String: DecisionAnswer] = [:]
    for (key, question) in questions {
      guard let entry = object[key] as? [String: Any] else {
        throw ModelError.malformed("no answer for \(key)")
      }
      switch question {
      case .noul:
        guard let raw = (entry["probability"] as? NSNumber)?.doubleValue else {
          throw ModelError.malformed("missing probability for \(key)")
        }
        parsed[key] = .noul(min(1, max(0, raw)))
      case .choice(_, let options):
        guard let choice = entry["choice"] as? String, options.contains(where: { $0.key == choice }) else {
          throw ModelError.malformed("invalid choice for \(key)")
        }
        let prob = min(1, max(0, (entry["probability"] as? NSNumber)?.doubleValue ?? 0.8))
        parsed[key] = .choice(choice, [choice: prob])
      }
    }
    return parsed
  }

  static func extractJSONObject(from text: String) throws -> [String: Any] {
    guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
      let object = try JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
    else {
      throw ModelError.malformed("no JSON content")
    }
    return object
  }
}

extension OpenRouter {
  static func geminiParts(_ parts: [StatePart], extraText: String? = nil) -> [JSONValue] {
    var out: [JSONValue] = parts.map { part in
      switch part {
      case .text(let text):
        return .object([("text", .string(text))])
      case .image(let jpeg):
        return .object([
          (
            "inline_data",
            .object([
              ("mime_type", .string("image/jpeg")),
              ("data", .string(jpeg.base64EncodedString())),
            ])
          )
        ])
      }
    }
    if let extraText {
      out.append(.object([("text", .string(extraText))]))
    }
    return out
  }

  static func openAIContent(_ parts: [StatePart], extraText: String? = nil) -> JSONValue {
    var items: [JSONValue] = parts.map { part in
      switch part {
      case .text(let text):
        return .object([("type", .string("text")), ("text", .string(text))])
      case .image(let jpeg):
        return .object([
          ("type", .string("image_url")),
          ("image_url", .object([("url", .string("data:image/jpeg;base64," + jpeg.base64EncodedString()))])),
        ])
      }
    }
    if let extraText {
      items.append(.object([("type", .string("text")), ("text", .string(extraText))]))
    }
    return .array(items)
  }

  func postGemini(model: String, vertexExpress: Bool = false, body: JSONValue) async throws -> (text: String, usage: ModelUsage) {
    guard let rawKey = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty else {
      throw ModelError.missingKey
    }
    let candidates = (vertexExpress && model != "gemini-2.5-flash") ? [model, "gemini-2.5-flash"] : [model]
    var lastError: Error?
    for candidate in candidates {
      let endpoint = vertexExpress
        ? "https://aiplatform.googleapis.com/v1/publishers/google/models/\(candidate):generateContent"
        : "https://generativelanguage.googleapis.com/v1beta/models/\(candidate):generateContent"
      let url = URL(string: endpoint)!
      do {
        let (json, latency) = try await postAbsolute(url: url, headers: ["x-goog-api-key": rawKey], body: body)
        guard let candidatesList = json["candidates"] as? [[String: Any]],
          let content = candidatesList.first?["content"] as? [String: Any],
          let parts = content["parts"] as? [[String: Any]],
          let text = parts.compactMap({ $0["text"] as? String }).first
        else {
          throw ModelError.malformed("no Gemini candidate text")
        }
        let meta = json["usageMetadata"] as? [String: Any] ?? [:]
        let tokens = (meta["promptTokenCount"] as? Int) ?? 0
        return (text, ModelUsage(model: candidate, inputTokens: tokens, costUSD: 0, latencyMS: latency))
      } catch let err as ModelError {
        lastError = err
        if case .http(let status, _) = err, [403, 404].contains(status), candidate != candidates.last {
          continue
        }
        throw err
      }
    }
    throw lastError ?? ModelError.malformed("no Gemini model succeeded")
  }

  func postOpenAI(model: String, body: JSONValue) async throws -> (text: String, usage: ModelUsage) {
    guard let rawKey = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty else {
      throw ModelError.missingKey
    }
    let url = URL(string: "https://api.openai.com/v1/chat/completions")!
    let (json, latency) = try await postAbsolute(url: url, headers: ["Authorization": "Bearer \(rawKey)"], body: body)
    guard let choices = json["choices"] as? [[String: Any]],
      let message = choices.first?["message"] as? [String: Any],
      let text = message["content"] as? String
    else {
      throw ModelError.malformed("no OpenAI content")
    }
    return (text, Self.usage(json, model: model, latency: latency))
  }
}
