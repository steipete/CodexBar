import SwiftUI

/// Native pop-up settings selector shared by settings rows.
/// Older Xcode builds keep the SDK 26 workaround for disabled `Picker` rows on macOS 27 (#1904).
struct SettingsMenuPicker<Value: Hashable, Label: View, OptionLabel: View>: View {
    @Binding private var selection: Value
    private let options: [Value]
    private let label: () -> Label
    private let optionLabel: (Value) -> OptionLabel

    init(
        selection: Binding<Value>,
        options: [Value],
        @ViewBuilder label: @escaping () -> Label,
        @ViewBuilder optionLabel: @escaping (Value) -> OptionLabel)
    {
        self._selection = selection
        self.options = options
        self.label = label
        self.optionLabel = optionLabel
    }

    init(
        selection: Binding<Value>,
        optionTitle: KeyPath<Value, String>,
        @ViewBuilder label: @escaping () -> Label)
        where Value: CaseIterable, Value.AllCases == [Value], OptionLabel == Text
    {
        self.init(selection: selection, options: Value.allCases, label: label) {
            Text($0[keyPath: optionTitle])
        }
    }

    var body: some View {
        // Official Xcode 27 builds pair Swift 6.4 with SDK 27; older Xcode builds retain the workaround.
        #if compiler(>=6.4)
        Picker(selection: self.$selection) {
            // SwiftUI's selection binding retains the tagged list. Capturing self here closes the cycle.
            ForEach(
                SettingsMenuPickerOptions.displayed(self.options, selection: self.selection),
                id: \.self)
            { [optionLabel] option in
                optionLabel(option)
                    .tag(option)
            }
        } label: {
            self.label()
        }
        .pickerStyle(.menu)
        #else
        LabeledContent {
            Menu {
                ForEach(self.options, id: \.self) { option in
                    Button {
                        self.selection = option
                    } label: {
                        HStack {
                            if self.selection == option {
                                Image(systemName: "checkmark")
                            }
                            self.optionLabel(option)
                        }
                    }
                }
            } label: {
                self.optionLabel(self.selection)
                    .foregroundStyle(.primary)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
        } label: {
            self.label()
        }
        #endif
    }
}

enum SettingsMenuPickerOptions {
    /// Native `Picker` only shows a selection with a matching tag, so keep imported off-list values visible.
    static func displayed<Value: Hashable>(_ options: [Value], selection: Value) -> [Value] {
        options.contains(selection) ? options : options + [selection]
    }
}

enum MenuBarSettingsMenuOptions {
    static let unifiedIconSources = UnifiedIconSource.allCases
}

enum MenuSettingsMenuOptions {
    static let weeklyProgressWorkDays: [Int?] = [nil, 4, 5, 6, 7]

    static func weeklyProgressWorkDaysLabel(_ workDays: Int?) -> String {
        switch workDays {
        case nil: L("Automatic")
        case 4: L("4 days")
        case 5: L("5 days")
        case 7: L("7 days")
        case let workDays?: L("%d days", workDays)
        }
    }
}
