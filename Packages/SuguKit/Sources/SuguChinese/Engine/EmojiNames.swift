import Foundation

/// Chinese words that offer an emoji after them, from CLDR's emoji
/// annotations (Unicode-DFS-2016): 微笑 → 😊 follows 微笑 in the candidates.
/// `EmojiTable` reads what this writes, `微笑 TAB 😊` for each word.
public enum EmojiNames {
    /// Emoji that follow one word: each pushes the word's homophones down
    /// a row.
    static let emojiPerWord = 1

    /// The table from annotation files (`common/annotations/zh.xml` and
    /// `zh_Hant.xml`). A word offers an emoji when it is the emoji's name,
    /// or one of its keywords of two or more characters: single characters
    /// (脸, 好, 手) name too many emoji to be worth a candidate each time
    /// they are typed. Names come first, then keywords in CLDR's order.
    public static func table(fromAnnotations files: [Data]) -> String {
        var names: [String: [String]] = [:]
        var keywords: [String: [String]] = [:]
        for data in files {
            let parser = AnnotationParser()
            let xml = XMLParser(data: data)
            xml.delegate = parser
            xml.parse()
            for annotation in parser.annotations {
                let emoji = presented(annotation.emoji)
                if annotation.isName {
                    add(emoji, for: annotation.text, to: &names)
                } else {
                    for keyword in annotation.text.split(separator: "|") {
                        let word = keyword.trimmingCharacters(in: .whitespaces)
                        if word.count >= 2 { add(emoji, for: word, to: &keywords) }
                    }
                }
            }
        }
        var lines: [String] = []
        for word in Set(names.keys).union(keywords.keys).union(symbolNames.keys).sorted() where isHan(word) {
            var emoji: [String] = []
            for candidate in (names[word] ?? []) + (keywords[word] ?? []) where !emoji.contains(candidate) {
                emoji.append(candidate)
            }
            let symbols = symbolNames[word] ?? []
            let offered = symbols + emoji.filter { !symbols.contains($0) }.prefix(emojiPerWord)
            lines.append("\(word)\t\(offered.joined(separator: " "))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Symbols by the names Chinese input methods offer them under, which
    /// CLDR's annotations leave out or give one of (箭头 names only ←);
    /// written by Sugu, in both scripts, and only names that are not
    /// everyday words, whose homophones each symbol pushes down a row.
    /// They come before CLDR's emoji.
    static let symbolNames: [String: [String]] = {
        let simplified: [String: [String]] = [
            "箭头": ["→", "←", "↑", "↓"], "右箭头": ["→"], "左箭头": ["←"], "上箭头": ["↑"], "下箭头": ["↓"],
            "双向箭头": ["↔", "⇔"], "摄氏度": ["℃"], "华氏度": ["℉"], "对号": ["✓"], "错号": ["✗"],
            "五角星": ["★", "☆"], "无穷": ["∞"], "圆周率": ["π"], "注册商标": ["®"], "书名号": ["《》"],
            "求和": ["∑"], "空集": ["∅"],
            "阿尔法": ["α"], "贝塔": ["β"], "伽马": ["γ"], "德尔塔": ["δ", "Δ"], "西格玛": ["σ", "Σ"],
            "拉姆达": ["λ"], "欧米伽": ["ω", "Ω"], "千分号": ["‰"],
        ]
        let traditional: [String: String] = [
            "箭头": "箭頭", "右箭头": "右箭頭", "左箭头": "左箭頭", "上箭头": "上箭頭", "下箭头": "下箭頭",
            "双向箭头": "雙向箭頭", "摄氏度": "攝氏度", "华氏度": "華氏度", "对号": "對號", "错号": "錯號",
            "无穷": "無窮", "圆周率": "圓周率", "注册商标": "註冊商標", "书名号": "書名號",
            "贝塔": "貝塔",
            "伽马": "伽馬", "德尔塔": "德爾塔", "西格玛": "西格瑪", "拉姆达": "拉姆達", "千分号": "千分號",
        ]
        var names = simplified
        for (word, form) in traditional { names[form] = simplified[word] }
        return names
    }()

    private static func add(_ emoji: String, for word: String, to map: inout [String: [String]]) {
        map[word, default: []].append(emoji)
    }

    /// Characters that pinyin types.
    private static func isHan(_ word: String) -> Bool {
        word.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
    }

    /// The emoji as fully qualified: CLDR leaves out the presentation
    /// selector, without which symbols that draw as text unless asked (❤,
    /// ♂ in 🙆‍♂️, # in #️⃣) show as text or as separate pieces.
    private static func presented(_ emoji: String) -> String {
        let scalars = Array(emoji.unicodeScalars)
        var result = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            result.append(scalar)
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            if scalar.properties.isEmoji, !scalar.properties.isEmojiPresentation, !scalar.properties.isEmojiModifier,
               next != "\u{FE0F}", next?.properties.isEmojiModifier != true {
                result.append("\u{FE0F}")
            }
        }
        return String(result)
    }
}

private final class AnnotationParser: NSObject, XMLParserDelegate {
    struct Annotation {
        var emoji: String
        var isName: Bool
        var text: String
    }

    private(set) var annotations: [Annotation] = []
    private var current: Annotation?

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        guard element == "annotation", let emoji = attributes["cp"] else { return }
        current = Annotation(emoji: emoji, isName: attributes["type"] == "tts", text: "")
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        current?.text += string
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        guard element == "annotation", var annotation = current else { return }
        annotation.text = annotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !annotation.text.isEmpty { annotations.append(annotation) }
        current = nil
    }
}
