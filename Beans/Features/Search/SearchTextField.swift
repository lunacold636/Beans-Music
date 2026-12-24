import SwiftUI
import UIKit

// MARK: - 搜索输入框（UIKit 封装：根治中文输入法提交问题）

@MainActor
final class SearchFieldController {
    weak var textField: UITextField?

    func commit() -> String {
        guard let field = textField else { return "" }
        if field.markedTextRange != nil {
            field.unmarkText()
        }
        let text = field.text ?? ""
        field.resignFirstResponder()
        return text
    }

    func dismissKeyboard() {
        textField?.resignFirstResponder()
    }
}

struct SearchTextField: UIViewRepresentable {
    @Binding var text: String
    let controller: SearchFieldController
    var placeholder: String = ""
    let textColor: UIColor
    let onSubmit: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.font = BeansFont.appUIFont(15)
        field.textColor = textColor
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = .search
        field.clearButtonMode = .never
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.text = text
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        controller.textField = field
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        controller.textField = uiView
        if uiView.markedTextRange == nil, uiView.text != text {
            uiView.text = text
        }
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
        }
        let targetFont = BeansFont.appUIFont(15)
        if uiView.font != targetFont {
            uiView.font = targetFont
        }
        if uiView.textColor != textColor {
            uiView.textColor = textColor
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SearchTextField
        private var isSubmitting = false

        init(_ parent: SearchTextField) {
            self.parent = parent
        }

        @objc func textChanged(_ field: UITextField) {
            // 中文拼音等 IME 组字期间不提前回写绑定，避免打断候选词或发拼音片段搜索
            guard field.markedTextRange == nil else { return }
            let latest = field.text ?? ""
            if parent.text != latest {
                parent.text = latest
            }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            if field.markedTextRange != nil {
                field.unmarkText()
            }
            let trimmed = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            isSubmitting = true
            field.text = trimmed
            parent.onSubmit(trimmed)
            field.resignFirstResponder()
            isSubmitting = false
            return true
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            guard !isSubmitting else { return }
            let latest = field.text ?? ""
            if parent.text != latest {
                parent.text = latest
            }
        }
    }
}
