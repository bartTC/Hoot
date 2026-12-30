import Foundation
import SwiftTreeSitter
import TreeSitterYAML

/// Ordered metadata for display. Never resolve tags, aliases or external resources.
public struct YAMLProperty {
    public enum Value {
        case text(String)
        case boolean(Bool)
        case list([String])
        case group
    }

    public let key: String
    public let depth: Int
    public let value: Value

    /// Fall back to the original YAML if the presentation would lose information.
    public static func parse(_ yaml: String) -> [Self]? {
        let parser = Parser()
        guard (try? parser.setLanguage(Language(tree_sitter_yaml()))) != nil,
              let root = parser.parse(yaml)?.rootNode, !root.hasError else { return nil }
        let source = yaml as NSString
        var result: [Self] = []

        func unwrap(_ node: Node) -> Node {
            var node = node
            while ["stream", "document", "flow_node", "block_node", "plain_scalar", "block_sequence_item"]
                    .contains(node.nodeType ?? ""), node.namedChildCount == 1, let inner = node.namedChild(at: 0) {
                node = inner
            }
            return node
        }

        func scalar(_ node: Node) -> String? {
            let text = source.substring(with: node.range)
            switch node.nodeType {
            case "single_quote_scalar":
                return String(text.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            case "double_quote_scalar":
                return try? JSONDecoder().decode(String.self, from: Data(text.utf8))
            case "block_scalar":
                var lines = text.components(separatedBy: "\n")
                let marker = lines.removeFirst()
                guard ["|", "|-", "|+", ">", ">-", ">+"].contains(marker) else { return nil }
                let indent = lines.filter { !$0.isEmpty }.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
                let body = lines.map { String($0.dropFirst(indent)) }.joined(separator: "\n")
                return marker.hasPrefix(">") ? body.replacingOccurrences(
                    of: #"(?<=[^\n])\n(?=\S)"#, with: " ", options: .regularExpression) : body
            case "string_scalar", "integer_scalar", "float_scalar", "boolean_scalar", "null_scalar":
                return text
            default: return nil
            }
        }

        func append(_ map: Node, depth: Int) -> Bool {
            guard depth < 8, ["block_mapping", "flow_mapping"].contains(map.nodeType ?? ""),
                  map.namedChildCount > 0 else { return false }
            var keys = Set<String>()
            for index in 0..<map.namedChildCount {
                guard result.count < 128, let pair = map.namedChild(at: index),
                      let name = pair.child(byFieldName: "key"), let key = scalar(unwrap(name)),
                      !key.isEmpty, keys.insert(key).inserted else { return false }
                let value: Value
                if let child = pair.child(byFieldName: "value") {
                    let node = unwrap(child)
                    switch node.nodeType {
                    case "block_mapping", "flow_mapping":
                        result.append(Self(key: key, depth: depth, value: .group))
                        guard append(node, depth: depth + 1) else { return false }
                        continue
                    case "block_sequence", "flow_sequence":
                        guard node.namedChildCount <= 128 else { return false }
                        var items: [String] = []
                        for i in 0..<node.namedChildCount {
                            guard let item = node.namedChild(at: i), let text = scalar(unwrap(item)) else { return false }
                            items.append(text)
                        }
                        value = .list(items)
                    case "boolean_scalar":
                        guard let flag = scalar(node).flatMap({ Bool($0.lowercased()) }) else { return false }
                        value = .boolean(flag)
                    default:
                        guard let text = scalar(node) else { return false }
                        value = .text(text)
                    }
                } else {
                    value = .text("")
                }
                result.append(Self(key: key, depth: depth, value: value))
            }
            return true
        }
        return append(unwrap(root), depth: 0) ? result : nil
    }
}
