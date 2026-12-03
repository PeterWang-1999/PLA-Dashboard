import Foundation

enum TSVFieldParser {
    static func parseFields(_ line: String, delimiter: Character = "\t") -> [String] {
        if delimiter == "\t" {
            return line.components(separatedBy: "\t")
        }
        if delimiter == ",", line.contains("\"") {
            return parseQuotedCSVFields(line)
        }
        return line.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
    }

    private static func parseQuotedCSVFields(_ line: String) -> [String] {
        var fields: [String] = []
        var field = ""
        var index = line.startIndex
        var quoted = false
        var atFieldStart = true

        while index != line.endIndex {
            let character = line[index]
            line.formIndex(after: &index)
            if character == "\"", quoted {
                if index != line.endIndex, line[index] == "\"" {
                    field.append("\"")
                    line.formIndex(after: &index)
                } else {
                    quoted = false
                }
            } else if character == "\"", atFieldStart {
                quoted = true
                atFieldStart = false
            } else if character == ",", !quoted {
                fields.append(field)
                field = ""
                atFieldStart = true
            } else {
                field.append(character)
                atFieldStart = false
            }
        }

        fields.append(field)
        return fields
    }
}
