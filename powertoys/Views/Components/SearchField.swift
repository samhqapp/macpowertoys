import SamUI
import SwiftUI

struct NativeSearchField: View {
    @Binding var text: String
    var placeholder = "Search"
    var body: some View { SamSearchField(prompt: placeholder, text: $text, width: nil) }
}
