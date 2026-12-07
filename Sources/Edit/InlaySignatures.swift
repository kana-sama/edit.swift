import Foundation

/// Turn the server's argument labels into one signature per call, outside text layout.
enum InlaySignatures {
    private struct Argument {
        let start: Int
        var end: Int
        var name: String?
        var nested: [LSPInlayHint] = []
    }

    private struct Call {
        let opening: Int
        let depth: Int
        var arguments: [Argument]

        init(opening: Int, depth: Int) {
            self.opening = opening
            self.depth = depth
            arguments = [Argument(start: opening + 1, end: opening + 1)]
        }

        func labels(in text: NSString, language: SyntaxLanguage) -> [LSPInlayHint] {
            guard arguments.contains(where: { $0.name != nil }),
                  let callee = identifier(before: opening, in: text) else {
                return arguments.flatMap(\.nested)
            }
            let function = text.substring(with: callee)
            if language == .zig && (isObviousZigCall(function, at: callee.location, in: text) || repeatsAllNames(in: text)) {
                return arguments.flatMap(\.nested)
            }
            var label = function + "("
            var parameters: [LSPInlayHint.Parameter] = []
            var separate: [LSPInlayHint] = []
            for argument in arguments {
                guard let name = argument.name else {
                    separate += argument.nested
                    continue
                }
                if !parameters.isEmpty { label += ", " }
                parameters.append(.init(
                    argument: NSRange(location: argument.start - callee.location, length: argument.end - argument.start),
                    name: NSRange(location: label.utf16.count, length: name.utf16.count)
                ))
                label += name
                if argument.nested.count == 1, let child = argument.nested.first {
                    label += ": "
                    let base = label.utf16.count
                    for var parameter in child.parameters {
                        parameter.name.location += base
                        parameter.argument.location += child.offset - callee.location
                        parameters.append(parameter)
                    }
                    label += child.label
                } else {
                    separate += argument.nested
                }
            }
            label += ")"
            return [.init(offset: callee.location, label: label, parameters: parameters)] + separate
        }

        private func isObviousZigCall(_ function: String, at start: Int, in text: NSString) -> Bool {
            if obviousBuiltins.contains(function) { return true }
            guard hasDot(before: start, in: text) else {
                // Common direct aliases such as `const AutoHashMap = std.AutoHashMap`.
                guard let parameters = containerTypes[function] ?? directAliases[function] else { return false }
                return matches(parameters, in: text)
            }
            let receiver = identifier(before: start - 1, in: text)
            let module = receiver.map { text.substring(with: $0) }
            // The server supplies parameter names but no receiver type. A method name
            // alone is too broad for calls like map.put(key, value) or list.append(item).
            if let parameters = allocatorMethods[function] {
                if module == "Allocator" || module == "allocator" || module == "gpa" { return true }
                if parameters.count > 1 && matches(parameters, in: text) { return true }
            }
            if let parameters = routineMethods[function], matches(parameters, in: text, allowingAllocator: true) {
                return true
            }
            guard let receiver, let module else { return false }
            if module == "std" { return containerTypes[function] != nil && !hasDot(before: receiver.location, in: text) }
            guard obviousLibraryCalls[module]?.contains(function) == true else { return false }
            // Accept path, fs.path and std.fs.path, but leave custom.fs.path alone.
            var scope = receiver
            if module == "path", hasDot(before: scope.location, in: text),
               let parent = identifier(before: scope.location - 1, in: text), text.substring(with: parent) == "fs" {
                scope = parent
            }
            guard hasDot(before: scope.location, in: text) else { return true }
            guard let root = identifier(before: scope.location - 1, in: text) else { return false }
            return text.substring(with: root) == "std" && !hasDot(before: root.location, in: text)
        }

        private func hasDot(before start: Int, in text: NSString) -> Bool {
            start > 0 && text.character(at: start - 1) == 46
        }

        private func matches(_ parameters: [String], in text: NSString, allowingAllocator: Bool = false) -> Bool {
            var args = arguments[...]
            if let last = args.last, last.name == nil, last.end - last.start <= 4096,
               text.substring(with: NSRange(last.start..<last.end)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                args = args.dropLast() // trailing comma
            }
            if allowingAllocator, args.first?.name == "gpa" || args.first?.name == "allocator" {
                args = args.dropFirst()
            }
            return args.elementsEqual(parameters) { $0.name == $1 }
        }

        private func repeatsAllNames(in text: NSString) -> Bool {
            for (index, argument) in arguments.enumerated() {
                guard argument.end - argument.start <= 4096 else { return false }
                let expression = text.substring(with: NSRange(argument.start..<argument.end))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if expression.isEmpty && index == arguments.count - 1 { continue } // trailing comma
                guard let name = argument.name?.lowercased(),
                      let match = expression.wholeMatch(of: /(?:try\s+)?&?(?:[A-Za-z_]\w*\.)*([A-Za-z_]\w*)(?:\(\))?(?:\.\*|\.\?)?/)
                else { return false }
                let word = match.1.lowercased()
                if name == "gpa" && word.contains("alloc") { continue }
                guard word.contains(name), name.count * 2 > word.count else { return false }
            }
            return true
        }
    }

    private static let allocatorMethods = [
        "alloc": ["T", "n"], "free": ["memory"], "create": ["T"], "destroy": ["ptr"],
        "dupe": ["T", "m"], "realloc": ["old_mem", "new_n"], "resize": ["allocation", "new_len"],
        "remap": ["allocation", "new_len"], "print": ["format", "args"],
    ]

    private static let directAliases = [
        "assert": ["ok"], "expect": ["ok"], "print": ["fmt", "args"], "allocPrint": ["gpa", "fmt", "args"],
    ]

    private static let containerTypes = [
        "AutoHashMap": ["K", "V"], "AutoHashMapUnmanaged": ["K", "V"],
        "AutoArrayHashMap": ["K", "V"], "AutoArrayHashMapUnmanaged": ["K", "V"],
        "StringHashMap": ["V"], "StringHashMapUnmanaged": ["V"], "StaticStringMap": ["V"],
        "StringArrayHashMap": ["V"], "StringArrayHashMapUnmanaged": ["V"],
        "ArrayList": ["T"], "ArrayListUnmanaged": ["T"], "MultiArrayList": ["T"], "Deque": ["T"],
        "EnumArray": ["E", "V"], "EnumMap": ["E", "V"], "EnumSet": ["E"], "StaticBitSet": ["size"],
    ]

    // Managed and unmanaged containers differ by a leading allocator argument.
    private static let routineMethods: [String: [String]] = [
        "init": [], "deinit": [], "clearAndFree": [], "toOwnedSlice": [], "addOne": [],
        "initCapacity": ["capacity"], "ensureTotalCapacity": ["new_capacity"], "ensureUnusedCapacity": ["additional_count"],
        "append": ["item"], "appendAssumeCapacity": ["item"], "appendSlice": ["items"], "appendSliceAssumeCapacity": ["items"],
        "pushFront": ["item"], "pushBack": ["item"], "pushFrontSlice": ["items"], "pushBackSlice": ["items"],
        "get": ["key"], "getPtr": ["key"], "getEntry": ["key"], "getIndex": ["key"], "contains": ["key"],
        "getOrPut": ["key"], "getOrPutAssumeCapacity": ["key"], "remove": ["key"], "fetchRemove": ["key"],
        "put": ["key", "value"], "putNoClobber": ["key", "value"], "putAssumeCapacity": ["key", "value"],
        "putAssumeCapacityNoClobber": ["key", "value"], "fetchPut": ["key", "value"], "getOrPutValue": ["key", "value"],
        "writeAll": ["bytes"], "writeByte": ["byte"], "readSliceAll": ["buffer"], "print": ["fmt", "args"],
    ]

    private static let obviousLibraryCalls: [String: Set<String>] = [
        "hash_map": ["AutoHashMap", "AutoHashMapUnmanaged", "StringHashMap", "StringHashMapUnmanaged", "AutoContext", "hashString", "eqlString"],
        "array_hash_map": ["Auto", "String", "AutoContext", "hashString", "eqlString"],
        "array_list": ["Managed"], "multi_array_list": ["MultiArrayList"], "deque": ["Deque"],
        "static_string_map": ["StaticStringMap"], "atomic": ["Value"], "bit_set": ["Static", "Integer"],
        "enums": ["EnumMap", "EnumArray", "EnumSet", "EnumMultiset", "values", "tagName", "fromInt"],
        "heap": ["MemoryPool"], "hash": ["int"], "sort": ["asc", "desc"],
        "debug": ["assert", "assertReadable", "print", "panic", "dumpHex"],
        "log": ["debug", "info", "warn", "err", "scoped"],
        "testing": ["expect", "expectError", "refAllDecls", "failPrint"],
        "fmt": ["allocPrint", "bufPrint", "comptimePrint", "count", "hex", "parseFloat"],
        "mem": [
            "eql", "order", "lessThan", "allEqual", "swap", "reverse", "reverseIterator", "len", "span", "sliceTo",
            "zeroes", "zeroInit", "asBytes", "toBytes", "bytesAsValue", "bytesToValue", "bytesAsSlice", "sliceAsBytes",
            "min", "max", "minMax", "findMin", "findMax", "findMinMax", "startsWith", "endsWith", "cutPrefix", "cutSuffix",
            "find", "findLast", "findScalar", "findScalarLast", "findAny", "findLastAny", "count", "countScalar",
            "trim", "trimStart", "trimEnd", "splitScalar", "splitAny", "splitSequence", "tokenizeScalar", "tokenizeAny",
            "tokenizeSequence", "concat", "littleToNative", "bigToNative", "nativeToLittle", "nativeToBig", "byteSwap",
            "byteSwapAllElements", "doNotOptimizeAway", "print",
        ],
        "math": [
            "maxInt", "minInt", "Log2Int", "Log2IntCeil", "ByteAlignedInt", "cast", "lossyCast", "order", "sign",
            "floatMin", "floatMax", "floatTrueMin", "floatEps", "floatEpsAt", "floatExponentBits", "floatMantissaBits",
            "floatFractionalBits", "inf", "nan", "snan", "isNan", "isInf", "isFinite", "isNormal", "isPositiveInf",
            "isNegativeInf", "isPositiveZero", "isNegativeZero", "isPowerOfTwo", "ceilPowerOfTwo", "floorPowerOfTwo",
            "ceilPowerOfTwoAssert", "add", "sub", "mul", "mulWide", "negate", "divFloor", "divTrunc", "divCeil", "divExact",
            "mod", "rem", "gcd", "lcm", "pow", "powi", "sqrt", "cbrt", "sin", "cos", "tan", "asin", "acos", "atan",
            "sinh", "cosh", "tanh", "exp", "exp2", "log2", "log10", "log2_int", "log2_int_ceil", "log10_int",
            "round", "trunc", "ceil", "floor", "radiansToDegrees", "degreesToRadians",
        ],
        "meta": [
            "Child", "Elem", "Tag", "FieldEnum", "DeclEnum", "BackingInt", "ArgsTuple", "Slice", "alignment", "sentinel",
            "declarations", "fieldInfo", "fieldNames", "fieldTypes", "fieldIndex", "tags", "activeTag", "eql", "stringToEnum",
            "isError", "hasFn", "hasMethod", "hasUniqueRepresentation",
        ],
        "ascii": [
            "isAlphanumeric", "isAlphabetic", "isControl", "isDigit", "isLower", "isPrint", "isGraphical", "isPunctuation",
            "isWhitespace", "isUpper", "isHex", "isAscii", "toUpper", "toLower", "eqlIgnoreCase", "startsWithIgnoreCase",
            "endsWithIgnoreCase", "findIgnoreCase", "orderIgnoreCase", "lessThanIgnoreCase",
        ],
        "unicode": [
            "utf8Decode", "utf8ValidCodepoint", "utf8CountCodepoints", "utf8ValidateSlice", "utf8ByteSequenceLength",
            "utf8CodepointSequenceLength", "utf16CountCodepoints", "utf16IsHighSurrogate", "utf16IsLowSurrogate",
            "utf8ToUtf16LeStringLiteral", "wtf8ToWtf16LeStringLiteral", "fmtUtf8", "fmtUtf16Le",
        ],
        "path": ["basename", "dirname", "extension", "stem", "isAbsolute", "isSep", "join", "joinZ", "componentIterator"],
    ]

    private static let obviousBuiltins: Set<String> = [
        "@import", "@embedFile", "@compileError", "@compileLog", "@panic", "@branchHint",
        "@min", "@max", "@abs", "@sqrt", "@sin", "@cos", "@tan", "@exp", "@exp2", "@log",
        "@log2", "@log10", "@floor", "@ceil", "@round", "@trunc", "@mod", "@rem",
        "@divExact", "@divFloor", "@divTrunc", "@divCeil", "@addWithOverflow", "@subWithOverflow",
        "@mulWithOverflow", "@shlWithOverflow", "@clz", "@ctz", "@popCount", "@bitReverse", "@byteSwap",
        "@splat", "@as", "@truncate", "@bitCast", "@intCast", "@floatCast", "@ptrCast", "@alignCast",
        "@constCast", "@volatileCast", "@addrSpaceCast", "@errorCast", "@intFromBool", "@intFromFloat",
        "@floatFromInt", "@intFromEnum", "@enumFromInt", "@intFromPtr", "@ptrFromInt", "@intFromError",
        "@errorFromInt", "@sizeOf", "@bitSizeOf", "@alignOf", "@TypeOf", "@typeInfo", "@typeName",
        "@tagName", "@errorName", "@Int", "@Vector", "@Tuple", "@setEvalBranchQuota", "@setRuntimeSafety",
    ]

    private static func identifier(before offset: Int, in text: NSString) -> NSRange? {
        var end = offset
        while end > 0, [9, 32].contains(text.character(at: end - 1)) { end -= 1 }
        guard var range = EditorWordBoundary.plainText.wordRange(containing: end - 1, within: 0..<end, in: text)
        else { return nil }
        if range.location > 0, text.character(at: range.location - 1) == 64 {
            range.location -= 1
            range.length += 1
        }
        return range
    }

    @concurrent static func labels(_ hints: [LSPInlayHint], in source: String, language: SyntaxLanguage,
                                   ignoring ignored: [NSRange]) async throws -> [LSPInlayHint] {
        let text = source as NSString
        var result: [LSPInlayHint] = []
        var names: [Int: String] = [:]
        for hint in hints {
            if hint.label.hasPrefix(": "), let name = identifier(before: hint.offset, in: text) {
                result.append(.init(offset: name.location, label: text.substring(with: name) + hint.label))
            } else if hint.label.hasSuffix(":") {
                names[hint.offset] = String(hint.label.dropLast())
            } else {
                result.append(hint)
            }
        }
        guard !names.isEmpty else { return result }
        // Match the original UTF-16 positions, skipping the same strings and comments as bracket navigation.
        var calls: [Call] = []
        var depth = 0
        var skip = ignored[...]
        var offset = 0
        while offset < text.length {
            if offset.isMultiple(of: 4096) { try Task.checkCancellation() }
            let top = calls.count - 1
            let direct = top >= 0 && calls[top].depth == depth
            if direct, let name = names[offset] {
                let index = calls[top].arguments.count - 1
                calls[top].arguments[index].name = name
            }
            while let range = skip.first, range.upperBound <= offset { skip.removeFirst() }
            if let range = skip.first, range.location <= offset {
                offset = range.upperBound
                continue
            }
            switch text.character(at: offset) {
            case 40: // (
                calls.append(Call(opening: offset, depth: depth))
            case 91, 123: depth += 1
            case 93, 125: depth = max(0, depth - 1)
            case 44 where direct: // ,
                let index = calls[top].arguments.count - 1
                calls[top].arguments[index].end = offset
                calls[top].arguments.append(Argument(start: offset + 1, end: offset + 1))
            case 41 where direct: // )
                var call = calls.removeLast()
                call.arguments[call.arguments.count - 1].end = offset
                let labels = call.labels(in: text, language: language)
                if !labels.isEmpty, top > 0, calls[top - 1].depth == depth {
                    let argument = calls[top - 1].arguments.count - 1
                    calls[top - 1].arguments[argument].nested += labels
                } else {
                    result += labels
                }
            default: break
            }
            offset += 1
        }
        for call in calls { result += call.arguments.flatMap(\.nested) }
        return result.sorted { $0.offset < $1.offset }
    }
}
