// Siri pour CarPlay : « Domicile, patient suivant », « Domicile, va chez Dubois », « Domicile, rentrer ».
// Les noms ne sont proposés à Siri que si le réglage « Nom du patient » n'est pas sur « Masqué ».
import AppIntents

@available(iOS 16.0, *)
struct PatientEntite: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Patient"
    static var defaultQuery = PatientRequete()

    var id: String
    var nom: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(nom)") }
}

@available(iOS 16.0, *)
struct PatientRequete: EntityQuery {
    @MainActor
    private func visibles() -> [PatientEntite] {
        TourneeCarPlay.shared.patients.filter { !$0.masque }.map { PatientEntite(id: $0.id, nom: $0.nom) }
    }

    func entities(for identifiers: [String]) async throws -> [PatientEntite] {
        await visibles().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [PatientEntite] {
        await visibles()
    }
}

@available(iOS 16.0, *)
struct AllerChezPatient: AppIntent {
    static var title: LocalizedStringResource = "Aller chez un patient"
    static var description = IntentDescription("Lance le guidage vers un patient de la tournée sur CarPlay.")

    @Parameter(title: "Patient")
    var patient: PatientEntite

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard TourneeCarPlay.shared.allerChez(patient.id) else {
            return .result(dialog: "Branchez l'iPhone à CarPlay pour lancer le guidage.")
        }
        return .result(dialog: "En route vers \(patient.nom).")
    }
}

@available(iOS 16.0, *)
struct PatientSuivant: AppIntent {
    static var title: LocalizedStringResource = "Patient suivant"
    static var description = IntentDescription("Lance le guidage vers la prochaine visite de la tournée sur CarPlay.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard TourneeCarPlay.shared.connecte else {
            return .result(dialog: "Branchez l'iPhone à CarPlay pour lancer le guidage.")
        }
        guard let p = TourneeCarPlay.shared.suivant() else {
            return .result(dialog: "La tournée est terminée.")
        }
        return .result(dialog: "En route vers \(p.nomGuidage).")
    }
}

@available(iOS 16.0, *)
struct RentrerIntention: AppIntent {
    static var title: LocalizedStringResource = "Rentrer"
    static var description = IntentDescription("Lance le guidage vers le domicile ou le cabinet sur CarPlay.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard TourneeCarPlay.shared.connecte else {
            return .result(dialog: "Branchez l'iPhone à CarPlay pour lancer le guidage.")
        }
        guard let r = TourneeCarPlay.shared.retour else {
            return .result(dialog: "Aucune adresse de retour n'est enregistrée dans Domicile.")
        }
        TourneeCarPlay.shared.rentrer()
        return .result(dialog: "En route vers \(r.nom).")
    }
}

@available(iOS 16.0, *)
struct DomicileRaccourcis: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PatientSuivant(),
                    phrases: ["\(.applicationName) patient suivant",
                              "Patient suivant avec \(.applicationName)",
                              "\(.applicationName) prochaine visite"],
                    shortTitle: "Patient suivant",
                    systemImageName: "car.fill")
        AppShortcut(intent: AllerChezPatient(),
                    phrases: ["\(.applicationName) va chez \(\.$patient)",
                              "Aller chez \(\.$patient) avec \(.applicationName)"],
                    shortTitle: "Aller chez un patient",
                    systemImageName: "person.fill")
        AppShortcut(intent: RentrerIntention(),
                    phrases: ["\(.applicationName) rentrer",
                              "Rentrer avec \(.applicationName)"],
                    shortTitle: "Rentrer",
                    systemImageName: "house.fill")
    }
}
