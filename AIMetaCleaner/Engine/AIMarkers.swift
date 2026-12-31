import Foundation

/// A piece of metadata that says an image was made or edited with AI.
struct AIFinding: Equatable, Sendable {
  let field: String
  let value: String

  init(field: String, value: String) {
    self.field = field
    self.value = String(value.prefix(2000))
  }
}

/// Decides which metadata counts as AI metadata.
enum AIMarkers {
  /// Tools are only looked for in fields that name the software or the
  /// source: a caption may mention OpenAI without the photo being generated.
  private static let tools = [
    "stable diffusion", "midjourney", "dall-e", "dall·e", "novelai", "comfyui", "invokeai",
    "fooocus", "firefly", "openai", "chatgpt", "gpt-4o", "gpt-image", "with google ai",
    "google generative ai", "leonardo.ai", "ideogram", "black forest labs", "flux.1", "swarmui",
    "bing image creator", "automatic1111", "ai generated", "ai-generated",
  ]

  private static let toolFields: Set<String> = [
    "software", "source", "credit", "creatortool", "processingsoftware", "hostcomputer", "make",
    "model", "originatingprogram", "history",
  ]

  /// Fields that only AI tools write.
  private static let generationFields: Set<String> = [
    "parameters", "prompt", "negative_prompt", "workflow", "generation_data", "dream",
    "sd-metadata", "invokeai_metadata", "invokeai_graph", "invokeai_workflow", "fooocus_scheme",
    "sui_image_params", "aisystemused", "aisystemversionused", "aipromptinformation",
    "aipromptwritername",
  ]

  /// All strings of one entry have to be there.
  private static let generationPatterns = [
    ["trainedalgorithmicmedia"], ["negative prompt:"], ["steps: ", "sampler: "],
    ["\"class_type\"", "\"inputs\""], ["sui_image_params"], ["job id: ", " --"],
  ]

  static func matches(field: String, text: String) -> Bool {
    let field = field.lowercased()
    return generationFields.contains(field) || hasGenerationData(text)
      || (toolFields.contains(field) && namesTool(text))
  }

  /// For blocks such as C2PA manifests, which mix many fields.
  static func matches(block: some Collection<UInt8>) -> Bool {
    // swift-format-ignore: OptionalStringDataConversion
    let text = String(decoding: block, as: UTF8.self)
    return hasGenerationData(text) || namesTool(text)
  }

  static func namesTool(_ text: String) -> Bool {
    let text = text.lowercased()
    return tools.contains { text.contains($0) }
  }

  private static func hasGenerationData(_ text: String) -> Bool {
    let text = text.lowercased()
    return generationPatterns.contains { $0.allSatisfy { text.contains($0) } }
  }
}
