import XCTest
@testable import DSHPet

final class ResearchModelPickerTests: XCTestCase {
    func testEmptyDirectoryDoesNotInviteTheUserToSelect() {
        let unauthorized = ResearchModelCatalog.Provider(id: "fixture", name: "Fixture", models: [],
                                                          error: "账号授权不可用")
        let catalog = ResearchModelCatalog(groups: [unauthorized], defaultSelection: nil)
        let presentation = ResearchModelCatalogPresentation(catalog: catalog, loading: false, error: nil)
        XCTAssertEqual(presentation, .empty)
        XCTAssertEqual(presentation.title(selectedModel: nil, conversationModel: nil), "没有可用模型")
    }

    func testExistingSessionModelDoesNotMaskDirectoryFailure() {
        let presentation = ResearchModelCatalogPresentation(catalog: nil, loading: false, error: "读取超时")
        XCTAssertEqual(presentation, .failed("读取超时"))
        XCTAssertEqual(presentation.title(selectedModel: "Previously selected", conversationModel: "Last used"),
                       "模型目录读取失败")
    }

    func testRefreshRetainsVisibleSelectionAndSuccessfulCatalogAllowsSelection() {
        let model = ResearchModelCatalog.Model(id: "fixture-model", name: "Fixture model", reasoning: nil)
        let provider = ResearchModelCatalog.Provider(id: "fixture", name: "Fixture", models: [model], error: nil)
        let catalog = ResearchModelCatalog(groups: [provider], defaultSelection: nil)
        let loading = ResearchModelCatalogPresentation(catalog: catalog, loading: true, error: nil)
        XCTAssertEqual(loading, .loading)
        XCTAssertEqual(loading.title(selectedModel: model.name, conversationModel: nil), model.name)
        let ready = ResearchModelCatalogPresentation(catalog: catalog, loading: false, error: nil)
        XCTAssertEqual(ready, .available)
        XCTAssertEqual(ready.title(selectedModel: nil, conversationModel: nil), "选择模型")
    }
}
