import Testing
@testable import DiveCore

struct PermissionPromptTests {
    @Test func systemPromptsAreRecognized() {
        #expect(PermissionPrompt.isOwner(executablePath: "/System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter"))
        #expect(PermissionPrompt.isOwner(executablePath: "/System/Library/Frameworks/Security.framework/Versions/A/MachServices/SecurityAgent.bundle/Contents/MacOS/SecurityAgent"))
    }

    @Test func otherAppsAreNot() {
        #expect(!PermissionPrompt.isOwner(executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"))
        #expect(!PermissionPrompt.isOwner(executablePath: "/Applications/SecurityAgent.app/Contents/MacOS/SecurityAgent"))
        #expect(!PermissionPrompt.isOwner(executablePath: ""))
    }
}
