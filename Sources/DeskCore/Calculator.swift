import Foundation

/// Expression evaluator: + - * / % ^, parentheses, constants and common functions.
public enum Calculator {
    public enum Failure: Error, Equatable { case syntax(String), divideByZero }

    public static func evaluate(_ s: String) throws -> Double {
        var p = Parser(Array(s.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "π", with: "pi").filter { !$0.isWhitespace }))
        let v = try p.sum()
        guard p.i == p.c.count else { throw Failure.syntax("Unexpected “\(p.c[p.i])”") }
        return v
    }

    public static func format(_ v: Double) -> String {
        if v.isNaN || v.isInfinite { return "Not a number" }
        if v == v.rounded(), abs(v) < 1e15 { return String(format: "%.0f", v == 0 ? 0 : v) }
        return String(format: "%.12g", v)
    }

    private struct Parser {
        let c: [Character]; var i = 0; var depth = 0
        init(_ c: [Character]) { self.c = c }
        func peek() -> Character? { i < c.count ? c[i] : nil }
        mutating func eat(_ x: Character) -> Bool { if peek() == x { i += 1; return true }; return false }

        mutating func sum() throws -> Double {
            var v = try product()
            while true {
                if eat("+") { v += try product() } else if eat("-") { v -= try product() } else { return v }
            }
        }
        mutating func product() throws -> Double {
            var v = try unary()
            while true {
                if eat("*") { v *= try unary() } else if peek() == "/" || peek() == "%" {
                    let op = c[i]; i += 1
                    let d = try unary()
                    guard d != 0 else { throw Failure.divideByZero }
                    v = op == "/" ? v / d : v.truncatingRemainder(dividingBy: d)
                } else { return v }
            }
        }
        // -2^2 is -4, so the sign binds looser than the power.
        mutating func unary() throws -> Double {
            // Every recursive path passes through here; stay well inside a 512 KB thread stack.
            depth += 1; defer { depth -= 1 }
            guard depth < 64 else { throw Failure.syntax("Too deeply nested") }
            var negative = false
            while let p = peek(), p == "-" || p == "+" { if p == "-" { negative.toggle() }; i += 1 }
            let v = try power()
            return negative ? -v : v
        }
        mutating func power() throws -> Double {
            let b = try atom()
            return eat("^") ? pow(b, try unary()) : b
        }
        mutating func atom() throws -> Double {
            if eat("(") {
                let v = try sum()
                guard eat(")") else { throw Failure.syntax("Missing )") }
                return v
            }
            let start = i
            while let p = peek(), p.isNumber || p == "." { i += 1 }
            if i > start {
                if peek() == "e", i + 1 < c.count, c[i + 1].isNumber || c[i + 1] == "-" {
                    i += 2
                    while let p = peek(), p.isNumber { i += 1 }
                }
                guard let v = Double(String(c[start..<i])) else { throw Failure.syntax("Bad number") }
                return v
            }
            while let p = peek(), p.isLetter { i += 1 }
            let name = String(c[start..<i]).lowercased()
            switch name {
            case "pi": return .pi
            case "e": return M_E
            case "": throw Failure.syntax(peek().map { "Unexpected “\($0)”" } ?? "Incomplete")
            default: break
            }
            let table: [String: (Double) -> Double] = ["sqrt": sqrt, "sin": sin, "cos": cos, "tan": tan, "ln": log,
                                                       "log": log10, "abs": abs, "exp": exp, "round": { $0.rounded() }]
            guard let f = table[name] else { throw Failure.syntax("Unknown “\(name)”") }
            guard eat("(") else { throw Failure.syntax("\(name) needs (") }
            let v = try sum()
            guard eat(")") else { throw Failure.syntax("Missing )") }
            return f(v)
        }
    }
}
