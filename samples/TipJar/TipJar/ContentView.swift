import SwiftUI

struct ContentView: View {
    @Bindable var model: TipCalculatorModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Bill") {
                    TextField("Amount", text: $model.billText)
                        .keyboardType(.decimalPad)
                    Stepper("Tip \(model.tipPercent) %", value: $model.tipPercent, in: 0...40, step: 5)
                }
                Section("People") {
                    HStack {
                        Button("−") { model.removePerson() }
                        Text("\(model.people)")
                        Button("+") { model.addPerson() }
                    }
                }
                Section("Each pays") {
                    Text(model.shareText).font(.largeTitle.monospacedDigit())
                    if model.people > 1 {
                        Text("split \(model.people) ways")
                    }
                }
            }
            .navigationTitle("Tip Jar")
            .toolbar { Button("Save") { model.save() }.disabled(!model.canSplit) }
        }
    }
}

#Preview {
    ContentView(model: TipCalculatorModel())
}
