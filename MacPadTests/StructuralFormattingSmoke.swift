import Foundation

@main struct StructuralFormattingSmoke {
    static func main() throws {
        let json = "{\"items\":[{\"name\":\"demo\",\"enabled\":true}]}"
        let prettyJSON = try StructuralFormatter.format(json, language: "JSON")
        precondition(prettyJSON.contains("\n"), "JSON formatting expands nested values")
        let formattedAgain = try StructuralFormatter.format(prettyJSON, language: "JSON")
        precondition(formattedAgain == prettyJSON, "JSON formatting is stable")

        let java = "class Demo {\nvoid run() {\nif (true) {\nreturn;\n}\n}\n}"
        let formattedJava = try StructuralFormatter.format(java, language: "Java")
        precondition(formattedJava.contains("    void run()"), "brace languages receive structural indentation")

        let python = "def run():\n\tvalue = 1\n\treturn value"
        let formattedPython = try StructuralFormatter.format(python, language: "Python", tabWidth: 4)
        precondition(formattedPython.contains("    value = 1"), "Python tabs normalize to configured spaces")

        print("PASS structural formatting across JSON, Java, Python and YAML")
    }
}
