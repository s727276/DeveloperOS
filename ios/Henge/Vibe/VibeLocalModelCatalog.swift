import Foundation

/// The two GGUF models Andrew can use. Both are uncensored ("abliterated") Qwen2.5-Coder
/// models from Hugging Face, stored in the app's private storage after one download.
/// This file uses only Foundation so the mock test can compile it on CI.
enum VibeLocalModelChoice: String, CaseIterable, Identifiable {
    case qwen7b
    case qwen14b

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qwen7b: return "Qwen2.5-Coder 7B abliterated"
        case .qwen14b: return "Qwen2.5-Coder 14B abliterated"
        }
    }

    var detail: String {
        switch self {
        case .qwen7b:
            return "Default model. A 4-bit GGUF file of about 4.7 GB. Runs on this iPhone with 12 GB of memory."
        case .qwen14b:
            return "Stronger and larger. A 4-bit GGUF file of about 9 GB. Needs more free storage and more memory. Use storage-heavy mode while the Mac runs."
        }
    }

    var fileName: String {
        switch self {
        case .qwen7b: return "Qwen2.5-Coder-7B-Instruct-abliterated-Q4_K_M.gguf"
        case .qwen14b: return "Qwen2.5-Coder-14B-Instruct-abliterated-Q4_K_M.gguf"
        }
    }

    var downloadURLString: String {
        switch self {
        case .qwen7b:
            return "https://huggingface.co/bartowski/Qwen2.5-Coder-7B-Instruct-abliterated-GGUF/resolve/main/Qwen2.5-Coder-7B-Instruct-abliterated-Q4_K_M.gguf"
        case .qwen14b:
            return "https://huggingface.co/bartowski/Qwen2.5-Coder-14B-Instruct-abliterated-GGUF/resolve/main/Qwen2.5-Coder-14B-Instruct-abliterated-Q4_K_M.gguf"
        }
    }

    var downloadURL: URL? { URL(string: downloadURLString) }

    var sizeText: String {
        switch self {
        case .qwen7b: return "About 4.7 GB"
        case .qwen14b: return "About 9.0 GB"
        }
    }

    var spokenSize: String {
        switch self {
        case .qwen7b: return "about 4.7 gigabytes"
        case .qwen14b: return "about 9 gigabytes"
        }
    }

    var approxBytes: Int64 {
        switch self {
        case .qwen7b: return 5_020_000_000
        case .qwen14b: return 9_650_000_000
        }
    }
}

/// Where the local model runs. Metal GPU is faster. CPU only keeps GPU memory free.
enum VibeLocalBackend: String, CaseIterable, Identifiable {
    case gpu
    case cpu

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gpu: return "Metal GPU"
        case .cpu: return "CPU only"
        }
    }

    var detail: String {
        switch self {
        case .gpu:
            return "Runs the model on the iPhone GPU with Metal. Faster answers. Uses the shared memory of the iPhone."
        case .cpu:
            return "Runs the model on the iPhone CPU. Slower answers. Keeps the GPU free."
        }
    }
}

/// Fixed names and numbers for the local model settings.
enum VibeLocalModelCatalog {
    static let defaultChoice: VibeLocalModelChoice = .qwen7b
    static let defaultBackend: VibeLocalBackend = .gpu
    static let gpuContextSize = 8192
    static let storageHeavyContextSize = 4096
    static let maxOutputTokens = 700
    static let modelKey = "vibe.local.model"
    static let backendKey = "vibe.local.backend"
    static let storageHeavyKey = "vibe.local.storageHeavy"
    static let importedNameKey = "vibe.local.importedName"
    static let importedSizeKey = "vibe.local.importedSize"
}
