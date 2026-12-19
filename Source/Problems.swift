import Foundation

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

let invalid = Problem("音频文件损坏或格式暂不支持")
