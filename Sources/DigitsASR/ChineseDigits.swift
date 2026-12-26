// ChineseDigits.swift
// 中文数字（1…99）⇄ Int：识别结果「八十一」→ 81，写回「81」→「八十一」。

import Foundation

public enum ChineseDigits {
    private static let unit: [Character: Int] = [
        "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let symbols = ["一", "二", "三", "四", "五", "六", "七", "八", "九"]

    /// 「八十一」→ 81；「十」→ 10；「两」→ 2；阿拉伯数字 "81" → 81。解析失败返回 nil。
    public static func parse(_ text: String) -> Int? {
        let s = String(text.filter { !$0.isWhitespace })
        if let n = Int(s) { return (1...99).contains(n) ? n : nil }
        guard !s.isEmpty else { return nil }
        if s == "十" { return 10 }
        guard let ten = s.firstIndex(of: "十") else {
            return s.count == 1 ? unit[s.first!] : nil
        }

        let head = s[s.startIndex..<ten]
        let tail = s[s.index(after: ten)...]
        let tens: Int
        if head.isEmpty { tens = 1 } else if head.count == 1, let d = unit[head.first!] { tens = d } else { return nil }
        if tail.isEmpty { return tens * 10 }
        guard tail.count == 1, let ones = unit[tail.first!] else { return nil }
        return tens * 10 + ones
    }

    /// 1…99 → 标准读法（「十」「十一」「二十一」「八十一」）。
    public static func chinese(_ number: Int) -> String {
        guard (1...99).contains(number) else { return String(number) }
        if number < 10 { return symbols[number - 1] }
        let tens = number / 10
        let ones = number % 10
        let prefix = tens == 1 ? "十" : symbols[tens - 1] + "十"
        return ones == 0 ? prefix : prefix + symbols[ones - 1]
    }
}
