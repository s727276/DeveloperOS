import Foundation

// Mock test for the on-device local agent brain (2.5.0). It compiles the same
// VibeLocalBrain.swift that ships in the app, drives tool calls end to end with a mock model
// and a mock Mac, and checks the safety rules. No model file and no network are needed.

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if ok {
        print("ok   \(what)")
    } else {
        failures += 1
        print("FAIL \(what)")
    }
}

let catalogDefault = VibeLocalModelCatalog.defaultChoice
check(catalogDefault == .qwen7b, "default model is Qwen2.5-Coder 7B abliterated")
check(VibeLocalModelChoice.allCases.contains(.qwen14b), "14B abliterated is offered as the larger option")
check(VibeLocalModelChoice.qwen7b.downloadURLString.contains("huggingface.co") && VibeLocalModelChoice.qwen7b.downloadURLString.hasSuffix("Q4_K_M.gguf"), "7B downloads a Q4_K_M GGUF from Hugging Face")
check(VibeLocalModelChoice.qwen14b.downloadURLString.contains("14B") && VibeLocalModelChoice.qwen14b.downloadURLString.hasSuffix("Q4_K_M.gguf"), "14B downloads a Q4_K_M GGUF from Hugging Face")
check(VibeLocalModelChoice.qwen14b.approxBytes > VibeLocalModelChoice.qwen7b.approxBytes, "14B is larger than 7B")

// Screen state with several controls.
let setupScreen = VibeScreenState(
    place: "welcome screen",
    app: "Setup Assistant",
    focusedRole: "",
    focusedLabel: "",
    items: [
        VibeScreenLine(label: "Welcome to Mac", role: "text", value: "", selected: false, checked: nil, focused: false),
        VibeScreenLine(label: "Continue", role: "button", value: "", selected: false, checked: nil, focused: false),
        VibeScreenLine(label: "Back", role: "button", value: "", selected: false, checked: nil, focused: false)
    ])
let screenText = VibeLocalBrain.screenText(setupScreen)
check(screenText.contains("welcome screen"), "screen text names the place")
check(screenText.contains("Continue [button]"), "screen text lists the Continue button")
check(screenText.contains("Focused control: none."), "screen text says when nothing has focus")

// Parser handles plain JSON, Hermes tool call tags, code fences and bad answers.
let parsed1 = VibeLocalBrain.parseCall("<tool_call>{\"name\": \"click\", \"arguments\": {\"name\": \"Continue\"}}</tool_call>")
check(parsed1 == VibeAgentCall(tool: "click", arguments: ["name": "Continue"]), "reads a Hermes style tool call")
let parsed2 = VibeLocalBrain.parseCall("Sure.\n```json\n{\"tool\": \"scroll\", \"arguments\": {\"direction\": \"down\", \"amount\": \"big\"}}\n```")
check(parsed2 == VibeAgentCall(tool: "scroll", arguments: ["direction": "down", "amount": "big"]), "reads a fenced JSON tool call")
let parsed3 = VibeLocalBrain.parseCall("{\"tool\":\"press_key\",\"arguments\":{\"key\":\"return\"}}")
check(parsed3?.tool == "press_key" && parsed3?.arguments["key"] == "return", "reads a plain JSON tool call")
check(VibeLocalBrain.parseCall("I think we should click Continue.") == nil, "plain words are not a tool call")
check(VibeLocalBrain.finalText("```\nAll done. The Mac is on the desktop.\n```") == "All done. The Mac is on the desktop.", "final text is cleaned for speaking")

// Scroll and safety helpers.
check(VibeLocalBrain.scrollMove(direction: "down", amount: "a lot") == "downBig", "scroll down a lot maps to downBig")
check(VibeLocalBrain.scrollMove(direction: "up", amount: "small") == "upSmall", "scroll up a little maps to upSmall")
check(VibeLocalBrain.typeRoute(fieldLabel: "Full Name", text: "Andrew", savedSecrets: ["S3cret!42"]) == .allow, "normal text in a plain field is allowed")
check(VibeLocalBrain.typeRoute(fieldLabel: "Password", text: "hello", savedSecrets: ["S3cret!42"]) == .useSaved, "a password field only takes the saved password")
check(VibeLocalBrain.typeRoute(fieldLabel: "Full Name", text: "S3cret!42", savedSecrets: ["S3cret!42"]) == .useSaved, "a saved secret is never typed as plain text")
if case .refuse = VibeLocalBrain.typeRoute(fieldLabel: "Full Name", text: "", savedSecrets: []) {
    check(true, "empty text is refused")
} else {
    check(false, "empty text is refused")
}

// End to end mock: mock model replies drive tool calls through the same loop the app uses.
final class MockMac {
    var clicks: [String] = []
    var typedText: [String] = []
    var typedFields: [String] = []
    var savedFields: [String] = []
    var keys: [String] = []
    var shells: [String] = []
    var prompts: [String] = []
    var replies: [String] = []
    var replyIndex = 0

    func act(_ call: VibeAgentCall) -> VibeToolOutcome {
        switch call.tool {
        case "click":
            let name = call.arguments["name"] ?? ""
            clicks.append(name)
            return .continueWith("Clicked \(name). The Mac is now on the name screen.")
        case "type_text":
            typedText.append(call.arguments["text"] ?? "")
            typedFields.append(call.arguments["field"] ?? "")
            return .continueWith("Typed in the \(call.arguments["field"] ?? "") field.")
        case "type_saved":
            savedFields.append(call.arguments["field"] ?? "")
            return .continueWith("Filled the password from the saved keychain. The value is not shown.")
        case "press_key":
            keys.append(call.arguments["key"] ?? "")
            return .continueWith("Pressed \(call.arguments["key"] ?? "").")
        case "scroll":
            return .continueWith("Scrolled.")
        case "run_shell":
            shells.append(call.arguments["command"] ?? "")
            return .continueWith("Exit status: success.\nok")
        case "finish":
            return .finished(call.arguments["summary"] ?? "")
        default:
            return .continueWith("Unknown tool \(call.tool).")
        }
    }

    func nextReply(prompt: String) -> String {
        prompts.append(prompt)
        guard replyIndex < replies.count else { return "{\"tool\":\"finish\",\"arguments\":{\"summary\":\"Done.\"}}" }
        let reply = replies[replyIndex]
        replyIndex += 1
        return reply
    }
}

let mock = MockMac()
mock.replies = [
    "<tool_call>{\"tool\":\"click\",\"arguments\":{\"name\":\"Continue\"}}</tool_call>",
    "<tool_call>{\"tool\":\"type_text\",\"arguments\":{\"text\":\"hello\",\"field\":\"name\"}}</tool_call>",
    "<tool_call>{\"tool\":\"type_text\",\"arguments\":{\"text\":\"S3cret!42\",\"field\":\"full name\"}}</tool_call>",
    "<tool_call>{\"tool\":\"type_saved\",\"arguments\":{\"field\":\"password\"}}</tool_call>",
    "<tool_call>{\"tool\":\"scroll\",\"arguments\":{\"direction\":\"down\",\"amount\":\"big\"}}</tool_call>",
    "<tool_call>{\"tool\":\"finish\",\"arguments\":{\"summary\":\"Set up the Mac and filled the name field.\"}}</tool_call>"
]

let run = await VibeLocalAgentLoop.run(
    prompt: "Click Continue, type hello in the name field, then finish.",
    memory: ["Earlier: the Mac was on the language screen."],
    maxSteps: 10,
    savedSecrets: ["S3cret!42"],
    readScreen: { setupScreen },
    act: { call in mock.act(call) },
    generate: { prompt in mock.nextReply(prompt: prompt) }
)

check(mock.clicks == ["Continue"], "mock model clicked Continue by name")
check(mock.typedText == ["hello"], "mock model typed normal text once, never the password")
check(mock.typedFields == ["name"], "mock model typed into the named field")
check(mock.savedFields == ["password", "password"], "saved password text was routed through type_saved")
check(mock.prompts.count == 6, "all six model replies drove one tool call each")
check(run.result.finished, "turn finished")
check(run.result.text == "Set up the Mac and filled the name field.", "spoken summary comes from the finish call")
check(run.memory.contains(where: { $0.contains("Continue [button]") }), "screen memory keeps what was on the Mac screen")
check(run.memory.contains(where: { $0.contains("Earlier: the Mac was on the language screen.") }), "earlier conversation memory is kept")
check(run.memory.contains(where: { $0.contains("value is not shown") }), "saved password fill is remembered without its value")
check(!mock.prompts.joined().contains("S3cret!42"), "the saved secret never reaches the model prompt")
check(mock.prompts.first?.contains("Current Mac screen:") == true, "the model gets the Mac screen state")
check(mock.prompts.first?.contains("welcome screen") == true, "the model sees the place on the Mac")
check(mock.prompts.last?.contains("click: Clicked Continue") == true, "the model sees the result of its earlier action")
check(mock.shells.isEmpty, "no shell command ran when the model did not ask for one")

// Several matches: the turn asks Andrew which one and stops without clicking.
final class ManyMac {
    var clicks = 0
    func act(_ call: VibeAgentCall) -> VibeToolOutcome {
        if call.tool == "click" { clicks += 1 }
        return .askUser("I found 2 matches for continue: 1, Continue. 2, Continue. Which one do you mean?")
    }
}
let many = ManyMac()
var replySent = false
let manyRun = await VibeLocalAgentLoop.run(
    prompt: "Click Continue.",
    memory: [],
    maxSteps: 4,
    savedSecrets: [],
    readScreen: { setupScreen },
    act: { call in many.act(call) },
    generate: { _ in
        if replySent { return "{\"tool\":\"finish\",\"arguments\":{\"summary\":\"Should not happen.\"}}" }
        replySent = true
        return "{\"tool\":\"click\",\"arguments\":{\"name\":\"Continue\"}}"
    }
)
check(!manyRun.result.finished, "many matches end the turn with a question")
check(manyRun.result.text.contains("Which one do you mean?"), "the question asks which match")
check(manyRun.result.steps == 1, "no guessing after several matches")

// Plain words from the model end the turn as the answer.
var plainReplies = 0
let plainRun = await VibeLocalAgentLoop.run(
    prompt: "What can I do next?",
    memory: [],
    maxSteps: 3,
    savedSecrets: [],
    readScreen: { nil },
    act: { _ in .continueWith("unused") },
    generate: { _ in
        plainReplies += 1
        return "I cannot read the Mac screen yet. The Mac is still starting."
    }
)
check(plainRun.result.finished && plainRun.result.text.contains("still starting"), "a plain answer from the model is spoken")
check(plainReplies == 1, "a plain answer ends the turn")

// The app's agent request builder must not contain any cloud endpoint or API key.
let sessionSource = (try? String(contentsOfFile: "ios/Henge/Vibe/VibeSession.swift", encoding: .utf8)) ?? ""
check(!sessionSource.isEmpty, "read VibeSession.swift for the no cloud check")
check(!sessionSource.contains("VibeSettings.apiKey"), "agent turn sends no API key")
check(!sessionSource.contains("VibeSettings.endpoint"), "agent turn sends no cloud endpoint")
check(!sessionSource.contains("VibeSettings.model)"), "agent turn sends no cloud model name")
check(sessionSource.contains("VibeLocalAgentLoop.run"), "agent turns run through the local model loop")
let guestSource = (try? String(contentsOfFile: "tools/vibe-agent.m", encoding: .utf8)) ?? ""
check(!guestSource.isEmpty, "read the guest helper for the no cloud check")
check(!guestSource.contains("postModel") && !guestSource.contains("httpsPost") && !guestSource.contains("chat/completions"), "the guest Mac helper has no cloud model path")
check(!guestSource.contains("apiKey") && !guestSource.contains("endpoint"), "the guest Mac helper takes no cloud settings")
let runnerSource = (try? String(contentsOfFile: "ios/Henge/Vibe/VibeLocalModelRunner.swift", encoding: .utf8)) ?? ""
check(!runnerSource.contains("URLSession") && !runnerSource.contains("http"), "the model runner does no network calls")

if failures > 0 {
    print("LOCAL BRAIN MOCK FAILED: \(failures)")
    exit(1)
}
print("LOCAL BRAIN MOCK OK")
