import Foundation

/// The structured output every provider must return. Field names are snake_case on the wire.
/// Labels are NOT decided by the model: the model reports what it sees, and
/// `LabelMapper` applies AnswerBar's deterministic rules.
public struct RawAnalysis: Codable, Sendable, Equatable {
    public var questions: [RawQuestion]

    public init(questions: [RawQuestion]) {
        self.questions = questions
    }
}

public struct RawQuestion: Codable, Sendable, Equatable {
    /// Number as printed on screen ("5", "Question 12", "3)"), or "" when none is visible.
    public var visibleNumber: String
    public var questionText: String
    /// single_choice | multiple_choice | true_false | open_ended | other
    public var questionType: String
    public var isComplete: Bool
    public var incompleteReason: String
    public var options: [RawOption]
    /// 1-based positions of the correct options in `options`.
    public var correctOptionPositions: [Int]
    /// The text of each correct option, repeated for a consistency check.
    public var correctOptionTexts: [String]
    /// answered | unresolved
    public var answerStatus: String
    public var explanation: String
    /// web_search | study_material | model_knowledge | visual_reasoning | none
    public var evidenceType: String
    public var sourceURLs: [String]
    public var usedStudyPassageIDs: [String]

    enum CodingKeys: String, CodingKey {
        case visibleNumber = "visible_number"
        case questionText = "question_text"
        case questionType = "question_type"
        case isComplete = "is_complete"
        case incompleteReason = "incomplete_reason"
        case options
        case correctOptionPositions = "correct_option_positions"
        case correctOptionTexts = "correct_option_texts"
        case answerStatus = "answer_status"
        case explanation
        case evidenceType = "evidence_type"
        case sourceURLs = "source_urls"
        case usedStudyPassageIDs = "used_study_passage_ids"
    }

    public init(visibleNumber: String, questionText: String, questionType: String, isComplete: Bool,
                incompleteReason: String = "", options: [RawOption], correctOptionPositions: [Int],
                correctOptionTexts: [String], answerStatus: String, explanation: String = "",
                evidenceType: String = "model_knowledge", sourceURLs: [String] = [],
                usedStudyPassageIDs: [String] = []) {
        self.visibleNumber = visibleNumber
        self.questionText = questionText
        self.questionType = questionType
        self.isComplete = isComplete
        self.incompleteReason = incompleteReason
        self.options = options
        self.correctOptionPositions = correctOptionPositions
        self.correctOptionTexts = correctOptionTexts
        self.answerStatus = answerStatus
        self.explanation = explanation
        self.evidenceType = evidenceType
        self.sourceURLs = sourceURLs
        self.usedStudyPassageIDs = usedStudyPassageIDs
    }

    /// Lenient decoding: providers without native schema enforcement sometimes omit
    /// optional-looking fields. Required semantic fields still fail validation later.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visibleNumber = (try? c.decode(String.self, forKey: .visibleNumber)) ?? ""
        questionText = try c.decode(String.self, forKey: .questionText)
        questionType = try c.decode(String.self, forKey: .questionType)
        isComplete = (try? c.decode(Bool.self, forKey: .isComplete)) ?? true
        incompleteReason = (try? c.decode(String.self, forKey: .incompleteReason)) ?? ""
        options = (try? c.decode([RawOption].self, forKey: .options)) ?? []
        correctOptionPositions = (try? c.decode([Int].self, forKey: .correctOptionPositions)) ?? []
        correctOptionTexts = (try? c.decode([String].self, forKey: .correctOptionTexts)) ?? []
        answerStatus = (try? c.decode(String.self, forKey: .answerStatus)) ?? "unresolved"
        explanation = (try? c.decode(String.self, forKey: .explanation)) ?? ""
        evidenceType = (try? c.decode(String.self, forKey: .evidenceType)) ?? "none"
        sourceURLs = (try? c.decode([String].self, forKey: .sourceURLs)) ?? []
        usedStudyPassageIDs = (try? c.decode([String].self, forKey: .usedStudyPassageIDs)) ?? []
    }
}

public struct RawOption: Codable, Sendable, Equatable {
    /// Label marker as printed ("A", "b)", "3."), or "" for unlabeled radio buttons/checkboxes.
    public var visibleLabel: String
    public var text: String
    /// "true" / "false" when the option means True/False (Pravda/Nepravda, Ano/Ne…), otherwise "none".
    public var truthValue: String

    enum CodingKeys: String, CodingKey {
        case visibleLabel = "visible_label"
        case text
        case truthValue = "truth_value"
    }

    public init(visibleLabel: String, text: String, truthValue: String = "none") {
        self.visibleLabel = visibleLabel
        self.text = text
        self.truthValue = truthValue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visibleLabel = (try? c.decode(String.self, forKey: .visibleLabel)) ?? ""
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        truthValue = (try? c.decode(String.self, forKey: .truthValue)) ?? "none"
    }
}

public enum AnalysisSchema {
    public static let name = "answerbar_question_analysis"

    /// JSON Schema shared by all providers. It avoids nullable types and other features
    /// that differ between vendors' structured-output subsets: every property is required,
    /// objects forbid additional properties, and "absent" is the empty string.
    public static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["questions"],
        "properties": [
            "questions": [
                "type": "array",
                "description": "Every question visible in the image, in visual reading order (top to bottom, then left to right).",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": [
                        "visible_number", "question_text", "question_type", "is_complete", "incomplete_reason",
                        "options", "correct_option_positions", "correct_option_texts", "answer_status",
                        "explanation", "evidence_type", "source_urls", "used_study_passage_ids"
                    ],
                    "properties": [
                        "visible_number": ["type": "string", "description": "Question number exactly as printed, or empty string if none is visible. Never invent one."],
                        "question_text": ["type": "string"],
                        "question_type": ["type": "string", "enum": ["single_choice", "multiple_choice", "true_false", "open_ended", "other"]],
                        "is_complete": ["type": "boolean", "description": "False if the question or any of its options is cut off, hidden or unreadable."],
                        "incomplete_reason": ["type": "string"],
                        "options": [
                            "type": "array",
                            "description": "All answer options in visual order.",
                            "items": [
                                "type": "object",
                                "additionalProperties": false,
                                "required": ["visible_label", "text", "truth_value"],
                                "properties": [
                                    "visible_label": ["type": "string", "description": "Printed label marker such as A, b), 3. — empty string for unlabeled radio buttons or checkboxes."],
                                    "text": ["type": "string"],
                                    "truth_value": ["type": "string", "enum": ["true", "false", "none"]]
                                ]
                            ]
                        ],
                        "correct_option_positions": ["type": "array", "items": ["type": "integer"], "description": "1-based positions in options of every correct option."],
                        "correct_option_texts": ["type": "array", "items": ["type": "string"], "description": "Text of each correct option, same order as correct_option_positions."],
                        "answer_status": ["type": "string", "enum": ["answered", "unresolved"]],
                        "explanation": ["type": "string", "description": "Short justification (max 3 sentences)."],
                        "evidence_type": ["type": "string", "enum": ["web_search", "study_material", "model_knowledge", "visual_reasoning", "none"]],
                        "source_urls": ["type": "array", "items": ["type": "string"], "description": "Only URLs actually returned by a web search in this request. Empty otherwise."],
                        "used_study_passage_ids": ["type": "array", "items": ["type": "string"]]
                    ]
                ]
            ]
        ]
    ]
}
