import PebbleKit
import SwiftUI

/// First run, and "Change address".
struct AddressForm: View {
    @Binding var text: String
    let save: (PebbleAddress) -> Void
    @State private var wrong = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Address", text: $text, prompt: Text(verbatim: "https://pebble.example"))
                    .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .onSubmit(submit)
                Button("Save", action: submit).disabled(text.isEmpty)
            }
            if wrong {
                Text("Enter an address that starts with https://. Only localhost may use http://.")
                    .font(.callout).foregroundStyle(.red)
            }
        }
        .onChange(of: text) { wrong = false }
    }

    private func submit() {
        guard let address = PebbleAddress(text) else {
            wrong = true
            return
        }
        text = address.url.absoluteString
        save(address)
    }
}

struct WelcomePage: View {
    let save: (PebbleAddress) -> Void
    @State private var address = ""

    var body: some View {
        VStack(spacing: 16) {
            Text("Where is your pebble?").font(.title2.bold())
            Text("Enter the address you use in the browser. You log in on the next page.")
                .foregroundStyle(.secondary)
            AddressForm(text: $address, save: save).frame(maxWidth: 420)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .tint(.moss)
    }
}

struct ProblemPage: View {
    let host: String
    let problem: String
    let retry: () -> Void
    let settings: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Pebble cannot be reached").font(.title2.bold())
            Text(host).font(.callout.monospaced()).foregroundStyle(.secondary)
            Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text("Is pebble running, and is Tailscale connected?").foregroundStyle(.secondary)
            HStack {
                Button("Settings…", action: settings)
                Button("Retry", action: retry).keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(.mossFill)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .tint(.moss)
    }
}
