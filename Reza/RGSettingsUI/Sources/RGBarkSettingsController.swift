import AccountContext
import Display
import Foundation
import ItemListUI
import RGItemListUI
import RGSimpleSettings
import RGStrings
import SwiftSignalKit
import TelegramPresentationData

private enum RGBarkField: Int32 {
    case backendURL
    case registrationToken
    case barkURL
}

private final class RGBarkArguments {
    let inputUpdated: (RGBarkField, String) -> Void
    let toggle: (Bool) -> Void
    let testBackend: () -> Void
    let testBark: () -> Void

    init(inputUpdated: @escaping (RGBarkField, String) -> Void, toggle: @escaping (Bool) -> Void, testBackend: @escaping () -> Void, testBark: @escaping () -> Void) {
        self.inputUpdated = inputUpdated
        self.toggle = toggle
        self.testBackend = testBackend
        self.testBark = testBark
    }
}

private enum RGBarkEntry: ItemListNodeEntry {
    case header(Int32, String)
    case input(RGBarkField, String, String, String, Bool)
    case toggle(String, Bool)
    case action(String, Bool)
    case footer(Int32, String)

    var section: ItemListSectionId {
        switch self {
        case .header(let section, _), .footer(let section, _): return section
        case .input, .toggle: return 0
        case .action: return 2
        }
    }

    var stableId: Int32 {
        switch self {
        case .header(let section, _): return section * 100
        case .input(let field, _, _, _, _): return 10 + field.rawValue
        case .toggle: return 40
        case .action(_, let bark): return bark ? 210 : 220
        case .footer(let section, _): return section * 100 + 90
        }
    }

    static func < (lhs: RGBarkEntry, rhs: RGBarkEntry) -> Bool { lhs.stableId < rhs.stableId }

    var settingsIdentifier: String? {
        switch self {
        case .input(let field, _, _, _, _): return ["backendURL", "registrationToken", "barkURL"][Int(field.rawValue)]
        case .toggle: return "barkEnabled"
        case .action(_, let bark): return bark ? "testBark" : "testBackend"
        default: return nil
        }
    }

    var tag: ItemListItemTag? { settingsIdentifier.map(RGSettingsItemTag.init) }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! RGBarkArguments
        switch self {
        case let .header(section, text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: section)
        case let .input(field, title, text, placeholder, password):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(string: title, textColor: presentationData.theme.list.itemPrimaryTextColor), text: text, placeholder: placeholder, type: password ? .password : .regular(capitalization: false, autocorrection: false), spacing: 8.0, clearType: .onFocus, tag: self.tag, sectionId: 0, textUpdated: { value in arguments.inputUpdated(field, value) }, action: {})
        case let .toggle(title, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, text: nil, value: value, sectionId: 0, style: .blocks, updated: arguments.toggle, tag: self.tag)
        case let .action(title, bark):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: 2, style: .blocks, action: bark ? arguments.testBark : arguments.testBackend, tag: self.tag)
        case let .footer(section, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        }
    }
}

private struct RGBarkLabels {
    let russian: Bool
    var title: String { russian ? "Сервер уведомлений" : "Notification Backend" }
    var backendURL: String { russian ? "URL сервера уведомлений" : "Notification Backend URL" }
    var backendPlaceholder: String { "https://notifications.example.com" }
    var token: String { russian ? "Токен регистрации" : "Registration Token" }
    var tokenPlaceholder: String { russian ? "Необязательно" : "Optional" }
    var bark: String { russian ? "Доставка через Bark" : "Bark Delivery" }
    var barkURL: String { russian ? "Bark Push URL" : "Bark Push URL" }
    var barkPlaceholder: String { "https://api.day.app/your-device-key" }
    var testBackend: String { russian ? "Проверить сервер" : "Test Backend Connection" }
    var testBark: String { russian ? "Отправить тестовое уведомление" : "Send Test Bark Notification" }
    var footer: String { russian ? "Укажите URL совместимого сервера уведомлений Telegram. Registration Token нужен только если на сервере задан REGISTRATION_SECRET. Bark Push URL берётся из приложения Bark; это ключ доступа, не публикуйте его. Текст уведомлений передаётся через выбранный сервер." : "Enter the URL of a compatible Telegram notification backend. Registration Token is required only when the server uses REGISTRATION_SECRET. Get the Bark Push URL from the Bark app; treat it like a password. Notification text is sent through the selected server." }
    var barkFooter: String { russian ? "Bark работает как транспорт доставки: сервер уведомлений регистрирует устройство и пересылает события в Bark. Для полноценной доставки нужен настроенный backend." : "Bark is a delivery transport: the notification backend registers this device and forwards events to Bark. A configured backend is required for full delivery." }
}

private func rgBarkEntries(presentationData: PresentationData, testing: RGBarkTestState) -> [RGBarkEntry] {
    let labels = RGBarkLabels(russian: presentationData.strings.rgLanguageCode.hasPrefix("ru"))
    return [
        .header(0, labels.title),
        .input(.backendURL, labels.backendURL, RGNotificationBackend.backendURL, labels.backendPlaceholder, false),
        .input(.registrationToken, labels.token, RGNotificationBackend.registrationToken.isEmpty ? "" : "••••••••", labels.tokenPlaceholder, true),
        .toggle(labels.bark, RGNotificationBackend.barkEnabled),
        .input(.barkURL, labels.barkURL, RGNotificationBackend.barkPushURL, labels.barkPlaceholder, false),
        .footer(0, labels.footer),
        .header(1, labels.bark),
        .footer(1, labels.barkFooter),
        .action(testing == .backend ? "…" : labels.testBackend, false),
        .action(testing == .bark ? "…" : labels.testBark, true)
    ]
}

private enum RGBarkTestState { case none, backend, bark }

public func rgBarkSettingsController(context: AccountContext, focusSetting: String? = nil) -> ViewController {
    let updatePromise = ValuePromise<Int32>(0, ignoreRepeated: false)
    var updateValue: Int32 = 0
    var testing: RGBarkTestState = .none
    var presentControllerImpl: ((ViewController) -> Void)?
    let bump: () -> Void = { updateValue += 1; updatePromise.set(updateValue) }
    let presentResult: (String) -> Void = { text in
        let data = context.sharedContext.currentPresentationData.with { $0 }
        presentControllerImpl?(textAlertController(context: context, title: RGBarkLabels(russian: data.strings.rgLanguageCode.hasPrefix("ru")).title, text: text, actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]))
    }
    let arguments = RGBarkArguments(inputUpdated: { field, value in
        switch field {
        case .backendURL:
            RGNotificationBackend.backendURL = value
            if RGNotificationBackend.barkTransportEnabled() {
                #if DEBUG
                let sandbox = true
                #else
                let sandbox = false
                #endif
                RGNotificationBackend.syncCurrentDevice(sandbox: sandbox)
            }
        case .registrationToken: RGNotificationBackend.registrationToken = value == "••••••••" ? RGNotificationBackend.registrationToken : value
        case .barkURL:
            RGNotificationBackend.barkPushURL = value
            if RGNotificationBackend.barkTransportEnabled() {
                #if DEBUG
                let sandbox = true
                #else
                let sandbox = false
                #endif
                RGNotificationBackend.syncCurrentDevice(sandbox: sandbox)
            }
        }
    }, toggle: { value in
        let wasEnabled = RGNotificationBackend.barkEnabled
        RGNotificationBackend.barkEnabled = value
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        if value {
            RGNotificationBackend.syncCurrentDevice(sandbox: sandbox)
        } else if wasEnabled {
            RGNotificationBackend.disableBark(sandbox: sandbox)
        }
        bump()
    }, testBackend: {
        testing = .backend; bump()
        RGNotificationBackend.testBackend { result in
            testing = .none; bump()
            switch result { case .success(let text): presentResult(text.isEmpty ? "OK" : text); case .failure(let error): presentResult(error.localizedDescription) }
        }
    }, testBark: {
        testing = .bark; bump()
        RGNotificationBackend.testBark { result in
            testing = .none; bump()
            switch result { case .success: presentResult("Bark delivery works."); case .failure(let error): presentResult(error.localizedDescription) }
        }
    })
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, updatePromise.get())
    |> map { presentationData, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let labels = RGBarkLabels(russian: presentationData.strings.rgLanguageCode.hasPrefix("ru"))
        let entries = rgBarkEntries(presentationData: presentationData, testing: testing)
        let state = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(labels.title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let list = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, initialScrollToItem: nil, animateChanges: false)
        return (state, (list, arguments))
    }
    let controller = RGSettingsListController(context: context, state: signal)
    controller.focusSetting = focusSetting
    controller.navigationPresentation = .default
    presentControllerImpl = { [weak controller] alert in controller?.present(alert, in: .window(.root), with: nil) }
    return controller
}
