// Ponte tra Observation e Combine per le proprietà che `main.swift` (gruppo `sistema`) segue ancora con Combine:
// `store.$current` e `UpdateProgress.shared.$phase`. Da togliere quando `main.swift` passa a `Observations`
// o `withObservationTracking` (modifica descritta nella PR della migrazione a @Observable).

import Combine
import Observation

/// Valore osservabile da SwiftUI (Observation) e, tramite `$nome`, da Combine, come `@Published`.
/// In una classe `@Observable` va con `@ObservationIgnored`: il tracciamento lo fa la scatola interna,
/// letta e scritta a ogni accesso, quindi la vista che legge la proprietà si aggiorna come le altre.
/// Come `@Published`, ogni assegnazione avvisa (anche a valore uguale) e il publisher manda subito il valore
/// attuale a chi si iscrive; a differenza di `@Published` lo manda dopo il cambio, non prima.
@propertyWrapper
struct ObservablePublished<Value> {
    @Observable
    final class Box {
        var value: Value
        @ObservationIgnored let subject: CurrentValueSubject<Value, Never>
        init(_ value: Value) {
            self.value = value
            subject = CurrentValueSubject(value)
        }
    }

    private let box: Box

    init(wrappedValue: Value) { box = Box(wrappedValue) }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set {
            box.value = newValue
            box.subject.send(newValue)
        }
    }

    var projectedValue: AnyPublisher<Value, Never> { box.subject.eraseToAnyPublisher() }
}
