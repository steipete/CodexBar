import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct StepFunSourceModeTests {
    @Test
    func `StepFun uses direct HTTPS in both Linux CLI modes`() async {
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .stepfun, environment: ["STEPFUN_TOKEN": "fixture"]))
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode,
                provider: .stepfun,
                environment: ["STEPFUN_TOKEN": "fixture"],
                settings: .make(stepfun: .init(cookieSource: .off))))
        }
    }

    @Test
    func `environment cookie headers resolve only the Oasis token`() {
        let env = ["STEPFUN_TOKEN": "Oasis-Token=fixture; Oasis-Webid=ignored"]
        #expect(ProviderTokenResolver.resolution(for: .stepfun, environment: env)?.token == "fixture")
        #expect(StepFunSettingsReader.token(environment: ["STEPFUN_TOKEN": "Oasis-Token=; Oasis-Webid=old"]) == nil)
    }
}
