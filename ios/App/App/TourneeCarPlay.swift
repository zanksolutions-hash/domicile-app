// CarPlay de Domicile : carte Apple, tournée restante et guidage vocal sur l'écran de la voiture.
// Les patients viennent de la partie web (module CarPlayTournee) et restent sur l'iPhone.
// Seules des coordonnées partent chez Apple pour calculer l'itinéraire (MKDirections), jamais un nom.
import UIKit
import CarPlay
import MapKit
import AVFoundation
import Speech
import Capacitor
import WebKit

// MARK: - Patient de la tournée

struct PointRetour: Codable, Equatable {
    var nom: String
    var adresse: String
    var lat: Double
    var lon: Double
}

struct PatientCar: Codable, Equatable {
    var id: String
    var nom: String
    var adresse: String
    var lat: Double
    var lon: Double
    var tel: String
    var urgent: Bool
    var masque: Bool
    var note: String
    var creneau: String = ""

    /// Nom affiché dans la voiture : réglage « Nom du patient » de l'appli (complet, initiales ou masqué).
    func titre(_ rang: Int) -> String { masque ? "Visite \(rang)" : nom }
    var nomGuidage: String { masque ? "la prochaine visite" : nom }

    var coord: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

// MARK: - Contrôleur de la vue web avec le module CarPlay

class DomicileBridgeViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(CarPlayTourneePlugin())
        bridge?.registerPluginInstance(CarteNativePlugin())
    }

    /// Vue web capable de laisser passer les gestes vers la carte native placée dessous.
    override open func webView(with frame: CGRect, configuration: WKWebViewConfiguration) -> WKWebView {
        WebCarte(frame: frame, configuration: configuration)
    }
}

// MARK: - Module appelé depuis la partie web

@objc(CarPlayTourneePlugin)
public class CarPlayTourneePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "CarPlayTourneePlugin"
    public let jsName = "CarPlayTournee"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "maj", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "voix", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "voixEtat", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "voixTelecharger", returnType: CAPPluginReturnPromise)
    ]

    override public func load() {
        TourneeCarPlay.shared.plugin = self
        VoixNaturelle.shared.surEtat = { [weak self] e, p in
            self?.notifyListeners("voix", data: ["etat": e, "pct": p])
        }
    }

    /// Voix naturelle : où en est son téléchargement, et si le téléphone est en données mobiles.
    @objc func voixEtat(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            let v = VoixNaturelle.shared
            call.resolve(["etat": v.etat, "pct": v.pct, "mobile": v.mobile])
        }
    }

    @objc func voixTelecharger(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            VoixNaturelle.shared.telecharger()
            call.resolve()
        }
    }

    @objc func maj(_ call: CAPPluginCall) {
        let brut = call.options["patients"] as? [[String: Any]] ?? []
        let liste: [PatientCar] = brut.compactMap { d in
            guard let id = d["id"] as? String,
                  let lat = (d["lat"] as? NSNumber)?.doubleValue,
                  let lon = (d["lon"] as? NSNumber)?.doubleValue else { return nil }
            return PatientCar(id: id,
                              nom: d["nom"] as? String ?? "Patient",
                              adresse: d["adresse"] as? String ?? "",
                              lat: lat, lon: lon,
                              tel: d["tel"] as? String ?? "",
                              urgent: d["urgent"] as? Bool ?? false,
                              masque: d["masque"] as? Bool ?? false,
                              note: d["note"] as? String ?? "",
                              creneau: d["creneau"] as? String ?? "")
        }
        var retour: PointRetour?
        if let r = call.options["retour"] as? [String: Any],
           let lat = (r["lat"] as? NSNumber)?.doubleValue, let lon = (r["lon"] as? NSNumber)?.doubleValue {
            retour = PointRetour(nom: r["nom"] as? String ?? "Domicile", adresse: r["adresse"] as? String ?? "", lat: lat, lon: lon)
        }
        let qui = call.options["qui"] as? String ?? "votre soignant"
        let fem = call.options["fem"] as? Bool ?? false
        DispatchQueue.main.async {
            TourneeCarPlay.shared.majProfil(qui: qui, fem: fem, retour: retour)
            TourneeCarPlay.shared.majPatients(liste)
            call.resolve()
        }
    }

    /// Voix du guidage : « femme » ou « homme » ; `essai` = phrase à dire tout de suite (bouton Écouter).
    @objc func voix(_ call: CAPPluginCall) {
        if let g = call.options["genre"] as? String { VoixNaturelle.genre = g }
        let essai = call.options["essai"] as? String ?? ""
        DispatchQueue.main.async {
            if essai.isEmpty { VoixNaturelle.shared.preparer() } else { TourneeCarPlay.shared.essaiVoix(essai) }
            call.resolve(["naturelle": VoixNaturelle.shared.disponible])
        }
    }

    func visiteFaite(_ id: String) {
        notifyListeners("visite", data: ["id": id])
    }

    func basculerUrgent(_ id: String) {
        notifyListeners("urgent", data: ["id": id])
    }
}

// MARK: - Scène CarPlay

class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController,
                                  to window: CPWindow) {
        TourneeCarPlay.shared.scene = templateApplicationScene
        TourneeCarPlay.shared.connecter(interfaceController, window: window)
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        TourneeCarPlay.shared.deconnecter()
    }
}

class CarPlayTableauDelegate: UIResponder, CPTemplateApplicationDashboardSceneDelegate {
    func templateApplicationDashboardScene(_ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
                                           didConnect dashboardController: CPDashboardController,
                                           to window: UIWindow) {
        TourneeCarPlay.shared.connecterTableau(dashboardController, window: window)
    }

    func templateApplicationDashboardScene(_ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
                                           didDisconnect dashboardController: CPDashboardController,
                                           from window: UIWindow) {
        TourneeCarPlay.shared.deconnecterTableau()
    }
}

// MARK: - Carte affichée dans la voiture

class CarteCarPlayViewController: UIViewController {
    let carte = MKMapView()

    override func viewDidLoad() {
        super.viewDidLoad()
        carte.frame = view.bounds
        carte.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        carte.showsUserLocation = true
        carte.pointOfInterestFilter = .excludingAll
        carte.showsCompass = false
        carte.showsBuildings = true
        if #available(iOS 16.0, *) {
            carte.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .realistic)
        }
        view.addSubview(carte)
    }
}

// MARK: - Tournée et guidage

final class TourneeCarPlay: NSObject {
    static let shared = TourneeCarPlay()

    weak var plugin: CarPlayTourneePlugin?
    weak var scene: CPTemplateApplicationScene?
    private(set) var qui = "votre soignant"
    private var fem = false
    private(set) var retour: PointRetour?
    private var retardSignale = false
    private let vueTableau = CarteCarPlayViewController()
    private var tableau: CPDashboardController?
    var connecte: Bool { interface != nil }
    private(set) var patients: [PatientCar] = []

    private var interface: CPInterfaceController?
    private var fenetre: CPWindow?
    private let vue = CarteCarPlayViewController()
    private var modele: CPMapTemplate?
    private var listeAffichee: CPListTemplate?

    private let position = CLLocationManager()
    private var dernierePos: CLLocation?

    // Guidage en cours
    private var session: CPNavigationSession?
    private var trajet: CPTrip?
    private var cible: PatientCar?
    private var route: MKRoute?
    private var etapes: [MKRoute.Step] = []
    private var etapeIdx = 0
    private var manoeuvres: [CPManeuver] = []
    private var annonceProche = false
    private var annonceLoin = false
    /// sens de la marche, pour orienter la flèche de position
    var capPointeur: Double = 0
    private var annonceFinale = false
    private var horsRoute = 0
    private var recalcul = false
    private var traceRoute: MKPolyline?
    private var marqueur: MKPointAnnotation?
    /// vue immersive en 3D (caméra inclinée derrière la voiture), gardée sur l'appareil
    private var vue3D = UserDefaults.standard.object(forKey: "domicile-carplay-3d") as? Bool ?? true
    private var distanceCam: Double = 450
    /// pincement en cours : la caméra ne suit plus la voiture le temps du geste
    fileprivate var pincement = false
    fileprivate var distanceBase: Double = 450
    /// guidage recopié depuis le téléphone
    private var miroir = false
    private var miroirAttente: PatientCar?

    private let voix = AVSpeechSynthesizer()
    private var apresParole: (() -> Void)?
    private let reco = SFSpeechRecognizer(locale: Locale(identifier: "fr-BE")) ?? SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
    private let moteur = AVAudioEngine()
    private var demandeReco: SFSpeechAudioBufferRecognitionRequest?
    private var tacheReco: SFSpeechRecognitionTask?
    private var smsEnAttente: (PatientCar, String)?
    private var minuteurReco: Timer?
    private let cleSauvegarde = "domicile-carplay-patients"

    override init() {
        super.init()
        if let d = UserDefaults.standard.data(forKey: cleSauvegarde),
           let l = try? JSONDecoder().decode([PatientCar].self, from: d) {
            patients = l
        }
        if let d = UserDefaults.standard.data(forKey: cleSauvegarde + "-retour"),
           let r = try? JSONDecoder().decode(PointRetour?.self, from: d) { retour = r }
        qui = UserDefaults.standard.string(forKey: cleSauvegarde + "-qui") ?? qui
        fem = UserDefaults.standard.bool(forKey: cleSauvegarde + "-fem")
        position.delegate = self
        position.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        position.activityType = .automotiveNavigation
        voix.delegate = self
    }

    // MARK: Données venant du téléphone

    func majProfil(qui: String, fem: Bool, retour: PointRetour?) {
        self.qui = qui
        self.fem = fem
        self.retour = retour
        if let d = try? JSONEncoder().encode(retour) { UserDefaults.standard.set(d, forKey: cleSauvegarde + "-retour") }
        UserDefaults.standard.set(qui, forKey: cleSauvegarde + "-qui")
        UserDefaults.standard.set(fem, forKey: cleSauvegarde + "-fem")
    }

    func majPatients(_ l: [PatientCar]) {
        patients = l
        if #available(iOS 16.0, *) { DomicileRaccourcis.updateAppShortcutParameters() }
        majTableau()
        if let d = try? JSONEncoder().encode(l) { UserDefaults.standard.set(d, forKey: cleSauvegarde) }
        if let liste = listeAffichee { liste.updateSections(sectionsListe()) }
        majBoutons()
    }

    // MARK: Connexion à la voiture

    func connecter(_ ic: CPInterfaceController, window: CPWindow) {
        interface = ic
        fenetre = window
        window.rootViewController = vue
        vue.loadViewIfNeeded()
        vue.carte.delegate = self

        let m = CPMapTemplate()
        m.mapDelegate = self
        m.automaticallyHidesNavigationBar = false
        // iOS 26.4 colore le panneau de guidage en rouge : on redemande le gris foncé d'Apple
        m.guidanceBackgroundColor = UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1)
        m.tripEstimateStyle = .dark
        modele = m
        majBoutons()
        ic.setRootTemplate(m, animated: false, completion: nil)

        position.requestWhenInUseAuthorization()
        position.startUpdatingLocation()
        suivre()
        // le téléphone revient à la liste des visites ; un guidage en cours passe à la voiture
        plugin?.notifyListeners("ecran", data: ["etat": "on"])
        if let p = miroirAttente {
            lancerMiroir(p, relais: true)
            surRelais?()
        }
    }

    func deconnecter() {
        terminerGuidage(annule: true)
        position.stopUpdatingLocation()
        interface = nil
        fenetre = nil
        modele = nil
        listeAffichee = nil
    }

    private func majBoutons() {
        guard let m = modele else { return }
        let tournee = CPBarButton(title: "Mes domiciles") { [weak self] _ in self?.montrerListe() }
        if session != nil, let p = cible {
            let fin = CPBarButton(title: "Arrêter") { [weak self] _ in self?.terminerGuidage(annule: true) }
            m.leadingNavigationBarButtons = [tournee, fin]
            let appel = CPBarButton(image: UIImage(systemName: "phone.fill")!) { [weak self] _ in self?.appeler(p) }
            let sms = CPBarButton(image: UIImage(systemName: "message.fill")!) { [weak self] _ in self?.proposerMessage(p) }
            appel.isEnabled = !p.tel.isEmpty
            sms.isEnabled = !p.tel.isEmpty
            m.trailingNavigationBarButtons = [appel, sms]
        } else {
            m.leadingNavigationBarButtons = [tournee]
            if let p = patients.first {
                let suivant = CPBarButton(title: "Suivant") { [weak self] _ in self?.choisir(p) }
                m.trailingNavigationBarButtons = [suivant]
            } else if retour != nil {
                let rentrer = CPBarButton(title: "Rentrer") { [weak self] _ in self?.rentrer() }
                m.trailingNavigationBarButtons = [rentrer]
            } else {
                m.trailingNavigationBarButtons = []
            }
        }
        m.mapButtons = [
            boutonCarte(vue3D ? "map" : "cube") { [weak self] in self?.basculer3D() },
            boutonCarte("location.fill") { [weak self] in self?.recentrer() }
        ]
    }

    private func boutonCarte(_ symbole: String, _ action: @escaping () -> Void) -> CPMapButton {
        let b = CPMapButton { _ in action() }
        b.image = UIImage(systemName: symbole)
        return b
    }

    private func recentrer() {
        suivre()
    }

    /// Carte qui suit la voiture, caméra gérée ici en 3D comme en 2D (la boussole d'Apple faisait
    /// trembler la carte et la flèche à l'arrêt).
    private func suivre() {
        vue.carte.setUserTrackingMode(.none, animated: false)
        if let l = dernierePos { suivreCamera(l, duree: 0.6) }
    }

    private func suivreCamera(_ l: CLLocation, duree: TimeInterval = 1) {
        guard !(trajet != nil && session == nil), !pincement else { return }  // pas pendant l'aperçu du trajet ni un pincement
        let cap = capPointeur
        // centre un peu devant la voiture : elle apparaît vers le tiers bas de l'écran, comme dans Plans
        let avance = vue3D ? distanceCam * 0.12 : distanceCam * 0.08
        let r = cap * .pi / 180
        let lat = l.coordinate.latitude + (avance * cos(r)) / 111_320
        let lon = l.coordinate.longitude + (avance * sin(r)) / (111_320 * cos(l.coordinate.latitude * .pi / 180))
        let cam = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                              fromDistance: distanceCam, pitch: vue3D ? 55 : 0, heading: cap)
        UIView.animate(withDuration: duree, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) {
            self.vue.carte.camera = cam
        }
    }

    private func basculer3D() {
        vue3D.toggle()
        UserDefaults.standard.set(vue3D, forKey: "domicile-carplay-3d")
        majBoutons()
        suivre()
    }

    /// Pincement sur l'écran de la voiture : `echelle` > 1 rapproche, < 1 éloigne.
    fileprivate func pincer(_ echelle: CGFloat) {
        guard echelle > 0 else { return }
        if !(trajet != nil && session == nil) {
            distanceCam = min(max(distanceBase / Double(echelle), 150), 20_000)
            if let l = dernierePos {
                let cap = capPointeur, avance = vue3D ? distanceCam * 0.12 : distanceCam * 0.08, r = cap * .pi / 180
                let c = l.coordinate
                vue.carte.camera = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(
                    latitude: c.latitude + (avance * cos(r)) / 111_320,
                    longitude: c.longitude + (avance * sin(r)) / (111_320 * cos(c.latitude * .pi / 180))),
                    fromDistance: distanceCam, pitch: vue3D ? 55 : 0, heading: cap)
            }
            return
        }
        let cam = vue.carte.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = min(max(distanceBase / Double(echelle), 150), 200_000)
        vue.carte.camera = cam
    }

    // MARK: Liste de la tournée

    private func sectionsListe() -> [CPListSection] {
        var fin: [CPListSection] = []
        if let r = retour {
            let item = CPListItem(text: "Rentrer : \(r.nom)", detailText: r.adresse,
                                  image: UIImage(systemName: "house.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal),
                                  accessoryImage: nil, accessoryType: .none)
            item.handler = { [weak self] _, fini in self?.rentrer(); fini() }
            fin = [CPListSection(items: [item], header: "Fin de tournée", sectionIndexTitle: nil)]
        }
        if patients.isEmpty {
            let vide = CPListItem(text: "Tournée terminée", detailText: "Aucun patient à voir.")
            return [CPListSection(items: [vide])] + fin
        }
        let maxi = CPListTemplate.maximumItemCount
        let rouge = UIColor(red: 0.90, green: 0.28, blue: 0.30, alpha: 1)
        var urgents: [CPListItem] = []
        var autres: [CPListItem] = []
        for (i, p) in patients.prefix(maxi).enumerated() {
            let img = p.urgent
                ? UIImage(systemName: "exclamationmark.circle.fill")?.withTintColor(rouge, renderingMode: .alwaysOriginal)
                : UIImage(systemName: "\(min(i + 1, 50)).circle.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal)
            let item = CPListItem(text: p.titre(i + 1), detailText: p.adresse, image: img,
                                  accessoryImage: nil, accessoryType: .disclosureIndicator)
            item.handler = { [weak self] _, fini in
                self?.fiche(p, rang: i + 1)
                fini()
            }
            if p.urgent { urgents.append(item) } else { autres.append(item) }
        }
        var s: [CPListSection] = []
        if !urgents.isEmpty { s.append(CPListSection(items: urgents, header: "Urgent", sectionIndexTitle: nil)) }
        if !autres.isEmpty { s.append(CPListSection(items: autres, header: urgents.isEmpty ? nil : "À voir", sectionIndexTitle: nil)) }
        return s + fin
    }

    private func montrerListe() {
        guard let ic = interface else { return }
        let l = CPListTemplate(title: "Mes domiciles", sections: sectionsListe())
        listeAffichee = l
        ic.pushTemplate(l, animated: true, completion: nil)
    }

    /// Fiche du patient (y aller, appeler, message, urgent), avec la flèche retour de CarPlay.
    private func fiche(_ p: PatientCar, rang: Int) {
        guard let ic = interface else { return }
        func ligne(_ texte: String, _ symbole: String, _ couleur: UIColor = .white, _ action: @escaping () -> Void) -> CPListItem {
            let it = CPListItem(text: texte, detailText: nil,
                                image: UIImage(systemName: symbole)?.withTintColor(couleur, renderingMode: .alwaysOriginal))
            it.handler = { _, fini in action(); fini() }
            return it
        }
        let vert = UIColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1)
        var items = [ligne("Y aller", "location.fill", vert) { [weak self] in self?.choisir(p) }]
        if !p.tel.isEmpty {
            items.append(ligne("Appeler", "phone.fill", vert) { [weak self] in
                ic.popToRootTemplate(animated: true, completion: nil)
                self?.listeAffichee = nil
                self?.appeler(p)
            })
            items.append(ligne("Message", "message.fill") { [weak self] in
                ic.popToRootTemplate(animated: true, completion: nil)
                self?.listeAffichee = nil
                self?.proposerMessage(p)
            })
        }
        let rouge = UIColor(red: 0.90, green: 0.28, blue: 0.30, alpha: 1)
        items.append(ligne(p.urgent ? "Retirer urgent" : "Urgent", "exclamationmark.circle.fill", p.urgent ? .white : rouge) { [weak self] in
            self?.plugin?.basculerUrgent(p.id)
            ic.popTemplate(animated: true, completion: nil)
        })
        let detail = [p.adresse, p.note].filter { !$0.isEmpty }.joined(separator: " · ")
        let t = CPListTemplate(title: p.titre(rang), sections: [CPListSection(items: items, header: detail.isEmpty ? nil : detail, sectionIndexTitle: nil)])
        ic.pushTemplate(t, animated: true, completion: nil)
    }

    // MARK: Appel et message

    private func numero(_ p: PatientCar) -> String {
        p.tel.filter { $0.isNumber || $0 == "+" }
    }

    private func appeler(_ p: PatientCar) {
        let n = numero(p)
        guard !n.isEmpty, let url = URL(string: "tel:" + n) else { return }
        // L'appel passe par la scène CarPlay pour s'afficher sur l'écran de la voiture.
        scene?.open(url, options: nil, completionHandler: nil)
    }

    private func minutesRestantes(_ p: PatientCar) -> Int {
        var sec: TimeInterval = 15 * 60
        if cible?.id == p.id, let r = route {
            let reste = etapeIdx < etapes.count ? etapes[etapeIdx...].reduce(0) { $0 + $1.distance } : r.distance
            sec = r.distance > 0 ? r.expectedTravelTime * reste / r.distance : r.expectedTravelTime
        }
        return max(5, Int((sec / 300).rounded()) * 5)
    }

    /// Lit le message à voix haute, puis attend « oui » (ou le bouton Envoyer) avant de l'envoyer.
    private func proposerMessage(_ p: PatientCar, texteImpose: String? = nil) {
        guard let m = modele, !numero(p).isEmpty else { return }
        let mn = minutesRestantes(p)
        let texte = texteImpose ?? "Bonjour, \(qui) arrive chez vous dans environ \(mn) minutes."
        smsEnAttente = (p, texte)
        let envoyer = CPAlertAction(title: "Envoyer", style: .default) { [weak self] _ in self?.confirmerMessage(true) }
        let annuler = CPAlertAction(title: "Annuler", style: .cancel) { [weak self] _ in self?.confirmerMessage(false) }
        m.present(navigationAlert: CPNavigationAlert(titleVariants: [p.masque ? "Message à la prochaine visite" : "Message à \(p.nom)"],
                                                     subtitleVariants: [texte + " Dites « oui » pour envoyer.", texte],
                                                     image: nil,
                                                     primaryAction: envoyer, secondaryAction: annuler, duration: 0),
                  animated: true)
        parler("Message pour \(p.nomGuidage). \(texte) Je l'envoie ?", puis: { [weak self] in
            self?.ecouterReponse()
        })
    }

    private func confirmerMessage(_ ok: Bool) {
        arreterEcoute()
        modele?.dismissNavigationAlert(animated: true, completion: { _ in })
        guard let attente = smsEnAttente else { return }
        smsEnAttente = nil
        guard ok else { parler("Message annulé."); return }
        var c = URLComponents()
        c.scheme = "sms"
        c.path = numero(attente.0)
        c.queryItems = [URLQueryItem(name: "body", value: attente.1)]
        guard let url = c.url else { return }
        // CarPlay n'ouvre pas toujours Messages : sinon le message est préparé sur le téléphone.
        let surTelephone = { [weak self] in
            UIApplication.shared.open(url, options: [:]) { ok in
                self?.parler(ok ? "Message prêt sur le téléphone. Touchez Envoyer une fois à l'arrêt." : "Impossible d'ouvrir Messages.")
            }
        }
        if let sc = scene {
            sc.open(url, options: nil) { ok in DispatchQueue.main.async { if !ok { surTelephone() } } }
        } else {
            surTelephone()
        }
    }

    /// Micro et reconnaissance vocale demandés sur le téléphone, avant de rouler.
    func demanderEcoute() {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { _ in
                DispatchQueue.main.async { AVAudioSession.sharedInstance().requestRecordPermission { _ in } }
            }
        } else if AVAudioSession.sharedInstance().recordPermission == .undetermined {
            AVAudioSession.sharedInstance().requestRecordPermission { _ in }
        }
    }

    private func ecouterReponse() {
        guard smsEnAttente != nil else { return }
        guard let reco = reco, reco.isAvailable,
              SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVAudioSession.sharedInstance().recordPermission == .granted else {
            // autorisation absente : la demande s'afficherait sur le téléphone, pas dans la voiture
            parler("Je ne peux pas écouter. Touchez Envoyer ou Annuler.")
            demanderEcoute()
            return
        }
        demarrerEcoute(reco)
    }

    private func demarrerEcoute(_ reco: SFSpeechRecognizer) {
        guard smsEnAttente != nil else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .allowBluetooth])
        try? s.setActive(true)
        let d = SFSpeechAudioBufferRecognitionRequest()
        d.shouldReportPartialResults = true
        if reco.supportsOnDeviceRecognition { d.requiresOnDeviceRecognition = true }
        demandeReco = d
        let entree = moteur.inputNode
        entree.removeTap(onBus: 0)
        entree.installTap(onBus: 0, bufferSize: 1024, format: entree.outputFormat(forBus: 0)) { buf, _ in d.append(buf) }
        moteur.prepare()
        do { try moteur.start() } catch { arreterEcoute(); return }
        tacheReco = reco.recognitionTask(with: d) { [weak self] res, err in
            let t = res?.bestTranscription.formattedString.lowercased() ?? ""
            DispatchQueue.main.async {
                guard let self = self, self.smsEnAttente != nil else { return }
                let mots = t.split(whereSeparator: { !$0.isLetter && $0 != "-" }).map(String.init)
                if mots.contains(where: { ["oui", "ouais", "envoie", "envoyer", "vas-y", "ok", "d'accord"].contains($0) }) { self.confirmerMessage(true) }
                else if mots.contains(where: { ["non", "annule", "annuler", "stop"].contains($0) }) { self.confirmerMessage(false) }
                else if err != nil { self.arreterEcoute(); self.parler("Je n'ai pas compris. Touchez Envoyer ou Annuler.") }
            }
        }
        minuteurReco?.invalidate()
        minuteurReco = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            guard let self = self, self.smsEnAttente != nil else { return }
            self.arreterEcoute()
            self.parler("Je n'ai pas entendu. Touchez Envoyer ou Annuler.")
        }
    }

    private func arreterEcoute() {
        minuteurReco?.invalidate()
        minuteurReco = nil
        if moteur.isRunning {
            moteur.stop()
            moteur.inputNode.removeTap(onBus: 0)
        }
        demandeReco?.endAudio()
        tacheReco?.cancel()
        demandeReco = nil
        tacheReco = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Aperçu de l'itinéraire

    private func choisir(_ p: PatientCar) {
        guard let ic = interface, let m = modele else { return }
        if ic.templates.count > 1 { ic.popToRootTemplate(animated: true, completion: nil) }
        listeAffichee = nil
        if session != nil { terminerGuidage(annule: true) }
        miroir = false
        cible = p
        calculer(vers: p) { [weak self] r in
            guard let self = self else { return }
            guard let r = r else {
                self.alerte("Itinéraire impossible", "Vérifiez la connexion du téléphone.")
                return
            }
            self.route = r
            self.dessiner(r, p)
            let dest = MKMapItem(placemark: MKPlacemark(coordinate: p.coord))
            dest.name = p.masque ? "Prochaine visite" : p.nom
            let choix = CPRouteChoice(summaryVariants: [self.resume(r)],
                                      additionalInformationVariants: [p.adresse],
                                      selectionSummaryVariants: [dest.name ?? ""])
            let t = CPTrip(origin: MKMapItem.forCurrentLocation(), destination: dest, routeChoices: [choix])
            self.trajet = t
            let textes = CPTripPreviewTextConfiguration(startButtonTitle: "Go",
                                                        additionalRoutesButtonTitle: nil,
                                                        overviewButtonTitle: nil)
            m.showTripPreviews([t], textConfiguration: textes)
            m.updateEstimates(self.estimation(r.distance, r.expectedTravelTime), for: t)
        }
    }

    private func calculer(vers p: PatientCar, fini: @escaping (MKRoute?) -> Void) {
        let req = MKDirections.Request()
        if let pos = dernierePos {
            req.source = MKMapItem(placemark: MKPlacemark(coordinate: pos.coordinate))
        } else {
            req.source = MKMapItem.forCurrentLocation()
        }
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: p.coord))
        req.transportType = .automobile
        MKDirections(request: req).calculate { rep, _ in
            DispatchQueue.main.async { fini(rep?.routes.first) }
        }
    }

    private func resume(_ r: MKRoute) -> String {
        let min = Int((r.expectedTravelTime / 60).rounded())
        let km = r.distance / 1000
        return String(format: "%d min · %.1f km", min, km).replacingOccurrences(of: ".", with: ",")
    }

    private func estimation(_ metres: CLLocationDistance, _ secondes: TimeInterval) -> CPTravelEstimates {
        // distances arrondies comme dans Plans : 54,4 m → 50 m, 29 530 m → 30 km
        let m = max(0, metres)
        let d: Measurement<UnitLength>
        if m < 1000 {
            let pas: Double = m < 100 ? 10 : 50
            d = Measurement(value: (m / pas).rounded() * pas, unit: .meters)
        } else if m < 10_000 {
            d = Measurement(value: (m / 100).rounded() / 10, unit: .kilometers)
        } else {
            d = Measurement(value: (m / 1000).rounded(), unit: .kilometers)
        }
        return CPTravelEstimates(distanceRemaining: d, timeRemaining: max(0, secondes))
    }

    private func dessiner(_ r: MKRoute, _ p: PatientCar) {
        let c = vue.carte
        if let t = traceRoute { c.removeOverlay(t) }
        if let m = marqueur { c.removeAnnotation(m) }
        if let t = traceRoute { vueTableau.carte.removeOverlay(t) }
        traceRoute = r.polyline
        c.addOverlay(r.polyline, level: .aboveRoads)
        if tableau != nil { vueTableau.carte.addOverlay(r.polyline, level: .aboveRoads) }
        let a = MKPointAnnotation()
        a.coordinate = p.coord
        a.title = p.masque ? nil : p.nom
        marqueur = a
        c.addAnnotation(a)
        if session == nil {
            c.setVisibleMapRect(r.polyline.boundingMapRect,
                                edgePadding: UIEdgeInsets(top: 60, left: 60, bottom: 60, right: 60),
                                animated: true)
        }
    }

    private func effacerTrace() {
        if let t = traceRoute { vue.carte.removeOverlay(t); vueTableau.carte.removeOverlay(t) }
        if let m = marqueur { vue.carte.removeAnnotation(m) }
        traceRoute = nil
        marqueur = nil
    }

    // MARK: Guidage

    private func demarrer(_ t: CPTrip) {
        guard let m = modele, let r = route else { return }
        m.hideTripPreviews()
        session = m.startNavigationSession(for: t)
        position.allowsBackgroundLocationUpdates = true
        position.pausesLocationUpdatesAutomatically = false
        etapes = r.steps.filter { !$0.instructions.isEmpty || $0 == r.steps.last }
        if etapes.first?.distance == 0 && etapes.count > 1 { etapes.removeFirst() }
        etapeIdx = 0
        horsRoute = 0
        construireManoeuvres()
        majBoutons()
        suivre()
        vueTableau.carte.setUserTrackingMode(.follow, animated: true)  // nord en haut : pas de tremblement de boussole
        retardSignale = false
        if let p = cible {
            annoncer("En route vers \(p.nomGuidage).")
            if let m = modele {
                let ok = CPAlertAction(title: "OK", style: .cancel) { _ in m.dismissNavigationAlert(animated: true, completion: { _ in }) }
                let appel = CPAlertAction(title: "Appeler", style: .default) { [weak self] _ in
                    m.dismissNavigationAlert(animated: true, completion: { _ in })
                    self?.appeler(p)
                }
                m.present(navigationAlert: CPNavigationAlert(titleVariants: [p.masque ? "Prochaine visite" : "Vers \(p.nom)"],
                                                             subtitleVariants: [p.adresse],
                                                             image: nil,
                                                             primaryAction: p.tel.isEmpty ? ok : appel,
                                                             secondaryAction: p.tel.isEmpty ? nil : ok,
                                                             duration: 6),
                          animated: true)
            }
        }
        afficherEtape()
    }

    private func construireManoeuvres() {
        manoeuvres = etapes.map { e in
            let mn = CPManeuver()
            var texte = e.instructions.isEmpty ? "Continuer" : e.instructions
            if e == etapes.last, let p = cible { texte = p.masque ? "Arrivée à destination" : "Arrivée chez \(p.nom)" }
            // panneau compact : la flèche dit le geste, le texte ne garde que la rue (la voix dit la phrase entière)
            mn.instructionVariants = [court(texte)]
            if let img = UIImage(systemName: symbole(texte)) {
                mn.symbolImage = img
            }
            mn.initialTravelEstimates = estimation(e.distance, 0)
            return mn
        }
    }

    /// Consigne raccourcie pour le panneau : « Rue de la Station », « 2e sortie · N90 », « Arrivée ».
    private func court(_ t: String) -> String {
        let s = t.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let bas = s.lowercased()
        if bas.hasPrefix("arrivée") { return s.count > 28 ? "Arrivée" : s }
        var rue = ""
        for cle in [" sur ", " vers ", " en direction de "] {
            if let r = s.range(of: cle, options: [.caseInsensitive, .backwards]) {
                rue = String(s[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if cle != " sur " { rue = "vers " + rue }
                break
            }
        }
        if bas.contains("rond-point") || bas.contains("giratoire"),
           let r = bas.range(of: "[0-9]+(re|e|ème|ere|ère)? sortie", options: .regularExpression) {
            let n = bas[r].prefix { $0.isNumber }
            let sortie = n == "1" ? "1re sortie" : "\(n)e sortie"
            return rue.isEmpty ? sortie : sortie + " · " + rue
        }
        if bas.contains("demi-tour") { return "Demi-tour" }
        return rue.isEmpty ? s : rue
    }

    private func symbole(_ t: String) -> String {
        let s = t.lowercased()
        if s.contains("arriv") || s.contains("destination") { return "mappin.circle.fill" }
        if s.contains("rond-point") || s.contains("giratoire") { return "arrow.triangle.turn.up.right.circle" }
        if s.contains("demi-tour") { return "arrow.uturn.left" }
        if s.contains("légèrement à droite") || s.contains("serrez à droite") { return "arrow.up.right" }
        if s.contains("légèrement à gauche") || s.contains("serrez à gauche") { return "arrow.up.left" }
        if s.contains("à droite") || s.contains("droite") { return "arrow.turn.up.right" }
        if s.contains("à gauche") || s.contains("gauche") { return "arrow.turn.up.left" }
        if s.contains("sortie") { return "arrow.up.right" }
        return "arrow.up"
    }

    private func afficherEtape() {
        guard let s = session, etapeIdx < manoeuvres.count else { return }
        // une seule consigne à l'écran : le panneau prend deux fois moins de place
        s.upcomingManeuvers = [manoeuvres[etapeIdx]]
        annonceProche = false
        annonceLoin = false
        annonceFinale = false
    }

    private func suivreGuidage(_ pos: CLLocation) {
        guard session != nil, let r = route, let t = trajet, let p = cible, etapeIdx < etapes.count else { return }

        // Arrivée
        let resteDest = pos.distance(from: CLLocation(latitude: p.lat, longitude: p.lon))
        if resteDest < 40 { arrivee(); return }

        // Écart à l'itinéraire : nouveau calcul
        if distance(pos, r.polyline) > 60 { horsRoute += 1 } else { horsRoute = 0 }
        if horsRoute >= 3 && !recalcul { recalculer(); return }

        // Étape courante : on passe à la suivante près de son point final
        let fin = dernierPoint(etapes[etapeIdx].polyline)
        var reste = pos.distance(from: fin)
        if reste < 25 && etapeIdx < etapes.count - 1 {
            etapeIdx += 1
            afficherEtape()
            let e = etapes[etapeIdx]
            reste = pos.distance(from: dernierPoint(e.polyline))
            // comme dans Plans : après un virage, on dit seulement combien de temps continuer (longs tronçons)
            if reste > 1500 {
                let idx = etapeIdx, dit = distanceDite(reste)
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self = self, self.session != nil, self.etapeIdx == idx, !self.annonceLoin else { return }
                    self.annoncer("Continuez pendant \(dit).")
                }
            }
        }
        // Annonces à l'approche, selon la vitesse : de loin, de près, puis au moment de tourner
        let e = etapes[etapeIdx]
        if !e.instructions.isEmpty {
            let v = max(pos.speed, 0)
            let loin: Double = v > 22 ? 2000 : v > 14 ? 800 : 400
            let proche: Double = v > 22 ? 500 : v > 14 ? 250 : 120
            let finale = max(35, v * 4)
            if !annonceFinale && reste < finale {
                annonceFinale = true; annonceProche = true; annonceLoin = true
                annoncer(e.instructions)
            } else if !annonceProche && reste < proche {
                annonceProche = true; annonceLoin = true
                if reste > finale * 1.5 { annoncer("Dans \(distanceDite(reste)), \(premiereLettreMin(e.instructions))") }
            } else if !annonceLoin && reste < loin {
                annonceLoin = true
                if reste > proche * 1.6 { annoncer("Dans \(distanceDite(reste)), \(premiereLettreMin(e.instructions))") }
            }
        }

        session?.updateEstimates(estimation(reste, 0), for: manoeuvres[etapeIdx])
        let apres = etapes[(etapeIdx + 1)...].reduce(0) { $0 + $1.distance }
        let total = reste + apres
        let temps = r.distance > 0 ? r.expectedTravelTime * total / r.distance : 0
        modele?.updateEstimates(estimation(total, temps), for: t)
        verifierRetard(p, secondes: temps)
    }

    /// « 800 mètres », « 1,5 kilomètre », « 3 kilomètres »
    private func distanceDite(_ m: Double) -> String {
        if m < 950 { return "\(max(50, arrondi(m))) mètres" }
        let k = (m / 500).rounded() / 2
        if k == k.rounded() { return "\(Int(k)) kilomètre" + (k >= 2 ? "s" : "") }
        return String(format: "%.1f", k).replacingOccurrences(of: ".", with: ",") + " kilomètre" + (k >= 2 ? "s" : "")
    }

    private func arrondi(_ m: Double) -> Int {
        m > 300 ? Int((m / 100).rounded()) * 100 : Int((m / 50).rounded()) * 50
    }

    private func premiereLettreMin(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.lowercased() + s.dropFirst()
    }

    private func recalculer() {
        guard let p = cible else { return }
        recalcul = true
        calculer(vers: p) { [weak self] r in
            guard let self = self else { return }
            self.recalcul = false
            self.horsRoute = 0
            guard let r = r, self.session != nil else { return }
            self.route = r
            self.dessiner(r, p)
            self.etapes = r.steps.filter { !$0.instructions.isEmpty || $0 == r.steps.last }
            if self.etapes.first?.distance == 0 && self.etapes.count > 1 { self.etapes.removeFirst() }
            self.etapeIdx = 0
            self.construireManoeuvres()
            self.afficherEtape()
            self.annoncer("Nouvel itinéraire.")
        }
    }

    private func arrivee() {
        guard let p = cible, let m = modele else { return }
        session?.finishTrip()
        session = nil
        if miroir {
            // le téléphone affiche l'arrivée (Visite faite, Fermer)
            terminerGuidage(annule: false)
            return
        }
        if p.id == "retour" {
            session = nil
            parler("Vous êtes \(fem ? "arrivée" : "arrivé"). Bonne fin de journée.")
            terminerGuidage(annule: false)
            return
        }
        parler("Vous êtes \(fem ? "arrivée" : "arrivé")" + (p.masque ? "." : " chez \(p.nom).") + (p.note.isEmpty ? "" : " Note : \(p.note)"))
        let fait = CPAlertAction(title: "Visite faite", style: .default) { [weak self] _ in
            m.dismissNavigationAlert(animated: true, completion: { _ in })
            self?.marquerFaite(p)
        }
        let fermer = CPAlertAction(title: "Fermer", style: .cancel) { _ in
            m.dismissNavigationAlert(animated: true, completion: { _ in })
        }
        let ar = fem ? "Arrivée" : "Arrivé"
        let a = CPNavigationAlert(titleVariants: [p.masque ? ar : "\(ar) chez \(p.nom)"],
                                  subtitleVariants: [p.note.isEmpty ? p.adresse : p.note],
                                  image: nil,
                                  primaryAction: fait,
                                  secondaryAction: fermer,
                                  duration: 0)
        m.present(navigationAlert: a, animated: true)
        terminerGuidage(annule: false)
    }

    func rentrer() {
        guard let r = retour else { return }
        choisir(PatientCar(id: "retour", nom: r.nom, adresse: r.adresse, lat: r.lat, lon: r.lon,
                           tel: "", urgent: false, masque: false, note: "", creneau: ""))
    }

    func allerChez(_ id: String) -> Bool {
        guard connecte else { return false }
        if id == "retour" { rentrer(); return retour != nil }
        guard let p = patients.first(where: { $0.id == id }) else { return false }
        choisir(p)
        return true
    }

    func suivant() -> PatientCar? {
        guard connecte, let p = patients.first else { return nil }
        choisir(p)
        return p
    }

    /// Prévient si l'heure d'arrivée dépasse le créneau du patient (matin : 12 h, après-midi : 18 h).
    private func verifierRetard(_ p: PatientCar, secondes: TimeInterval) {
        guard !retardSignale, !p.creneau.isEmpty, let m = modele else { return }
        let limite = p.creneau == "am" ? 12 : p.creneau == "pm" ? 18 : 0
        guard limite > 0, let fin = Calendar.current.date(bySettingHour: limite, minute: 0, second: 0, of: Date()) else { return }
        let arrivee = Date().addingTimeInterval(secondes)
        guard arrivee > fin else { return }
        retardSignale = true
        let f = DateFormatter()
        f.dateFormat = "H:mm"
        let h = f.string(from: arrivee)
        let creneau = p.creneau == "am" ? "du matin" : "de l'après-midi"
        let texte = "Bonjour, \(qui) a un peu de retard et sera chez vous vers \(h.replacingOccurrences(of: ":", with: " h "))."
        let prevenir = CPAlertAction(title: "Prévenir", style: .default) { [weak self] _ in
            m.dismissNavigationAlert(animated: true, completion: { _ in
                self?.proposerMessage(p, texteImpose: texte)
            })
        }
        let ok = CPAlertAction(title: "OK", style: .cancel) { _ in m.dismissNavigationAlert(animated: true, completion: { _ in }) }
        m.present(navigationAlert: CPNavigationAlert(titleVariants: ["Retard prévu"],
                                                     subtitleVariants: ["Arrivée vers \(h), après le créneau \(creneau)"],
                                                     image: nil,
                                                     primaryAction: p.tel.isEmpty ? ok : prevenir,
                                                     secondaryAction: p.tel.isEmpty ? nil : ok,
                                                     duration: 0),
                  animated: true)
        parler("Retard prévu chez \(p.nomGuidage) : arrivée vers \(h).")
    }

    // MARK: Écran d'accueil CarPlay (tableau de bord)

    func connecterTableau(_ c: CPDashboardController, window: UIWindow) {
        tableau = c
        window.rootViewController = vueTableau
        vueTableau.loadViewIfNeeded()
        vueTableau.carte.delegate = self
        vueTableau.carte.setUserTrackingMode(.follow, animated: false)
        if let t = traceRoute { vueTableau.carte.addOverlay(t, level: .aboveRoads) }
        majTableau()
    }

    func deconnecterTableau() {
        tableau = nil
    }

    private func majTableau() {
        guard let c = tableau else { return }
        var b: [CPDashboardButton] = []
        if let p = patients.first {
            b.append(CPDashboardButton(titleVariants: ["Patient suivant"], subtitleVariants: [p.titre(1)],
                                       image: UIImage(systemName: "cross.case.fill")!) { [weak self] _ in _ = self?.suivant() })
        }
        if let r = retour {
            b.append(CPDashboardButton(titleVariants: ["Rentrer"], subtitleVariants: [r.nom],
                                       image: UIImage(systemName: "house.fill")!) { [weak self] _ in self?.rentrer() })
        }
        c.shortcutButtons = b
    }

    private func marquerFaite(_ p: PatientCar) {
        plugin?.visiteFaite(p.id)
        // La partie web renverra la liste à jour ; en attendant on retire le patient ici.
        majPatients(patients.filter { $0.id != p.id })
    }

    private func terminerGuidage(annule: Bool) {
        if annule { session?.cancelTrip() }
        session = nil
        trajet = nil
        route = nil
        etapes = []
        manoeuvres = []
        modele?.hideTripPreviews()
        effacerTrace()
        position.allowsBackgroundLocationUpdates = false
        voix.stopSpeaking(at: .immediate)
        VoixNaturelle.shared.taire()
        miroir = false
        suivre()
        majBoutons()
    }

    private func alerte(_ titre: String, _ texte: String) {
        guard let m = modele else { return }
        let ok = CPAlertAction(title: "OK", style: .cancel) { _ in
            m.dismissNavigationAlert(animated: true, completion: { _ in })
        }
        m.present(navigationAlert: CPNavigationAlert(titleVariants: [titre], subtitleVariants: [texte], image: nil,
                                                     primaryAction: ok, secondaryAction: nil, duration: 6),
                  animated: true)
    }

    // MARK: Géométrie

    private func dernierPoint(_ l: MKPolyline) -> CLLocation {
        guard l.pointCount > 0 else { return CLLocation(latitude: 0, longitude: 0) }
        let c = l.points()[l.pointCount - 1].coordinate
        return CLLocation(latitude: c.latitude, longitude: c.longitude)
    }

    /// Distance en mètres entre la position et le tracé.
    private func distance(_ pos: CLLocation, _ l: MKPolyline) -> Double {
        let p = MKMapPoint(pos.coordinate)
        let pts = l.points()
        let n = l.pointCount
        guard n > 1 else { return 0 }
        var mini = Double.greatestFiniteMagnitude
        for i in 0..<(n - 1) {
            let a = pts[i], b = pts[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let lg = dx * dx + dy * dy
            var t = lg > 0 ? ((p.x - a.x) * dx + (p.y - a.y) * dy) / lg : 0
            t = max(0, min(1, t))
            let proj = MKMapPoint(x: a.x + t * dx, y: a.y + t * dy)
            mini = min(mini, p.distance(to: proj))
        }
        return mini
    }

    // MARK: Voix

    /// Consigne de route : muette quand le téléphone guide déjà (sa voix passe par la voiture).
    private func annoncer(_ texte: String) {
        if !miroir { parler(texte) }
    }

    // MARK: Guidage lancé sur le téléphone

    /// Le téléphone guide vers `p` (nil : guidage arrêté) ; CarPlay affiche le même trajet.
    /// appelé par le guidage du téléphone pour lui rendre la main quand CarPlay le reprend
    var surRelais: (() -> Void)?

    /// Guidage lancé sur le téléphone. Renvoie vrai si CarPlay le reprend (le téléphone s'arrête alors).
    @discardableResult
    func guidageTelephone(_ p: PatientCar?) -> Bool {
        miroirAttente = p
        if p != nil { demanderEcoute() }
        guard connecte else { return false }
        if let p = p {
            lancerMiroir(p, relais: true)
            return true
        } else if miroir {
            terminerGuidage(annule: true)
        }
        return false
    }

    private func lancerMiroir(_ p: PatientCar, relais: Bool = false) {
        guard let ic = interface, modele != nil else { return }
        if ic.templates.count > 1 { ic.popToRootTemplate(animated: false, completion: nil) }
        listeAffichee = nil
        if session != nil { terminerGuidage(annule: true) }
        miroir = !relais
        cible = p
        calculer(vers: p) { [weak self] r in
            guard let self = self, relais || self.miroir, self.cible == p, let r = r else { return }
            self.route = r
            self.dessiner(r, p)
            let dest = MKMapItem(placemark: MKPlacemark(coordinate: p.coord))
            dest.name = p.masque ? "Prochaine visite" : p.nom
            let choix = CPRouteChoice(summaryVariants: [self.resume(r)],
                                      additionalInformationVariants: [p.adresse],
                                      selectionSummaryVariants: [dest.name ?? ""])
            let t = CPTrip(origin: MKMapItem.forCurrentLocation(), destination: dest, routeChoices: [choix])
            self.trajet = t
            self.demarrer(t)
        }
    }

    private func parler(_ texte: String, puis: (() -> Void)? = nil) {
        apresParole = puis
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        if voix.isSpeaking { voix.stopSpeaking(at: .immediate) }
        // voix naturelle de l'appli ; la voix d'Apple si elle n'est pas prête à temps
        VoixNaturelle.shared.dire(texte, repli: { [weak self] in
            let u = AVSpeechUtterance(string: texte)
            u.voice = VoixGuidage.meilleure()
            u.rate = AVSpeechUtteranceDefaultSpeechRate
            self?.voix.speak(u)
        }, fin: { [weak self] in
            guard let self = self else { return }
            if let f = self.apresParole { self.apresParole = nil; f(); return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        })
    }

    /// Bouton « Écouter » des réglages de l'appli.
    func essaiVoix(_ texte: String) {
        parler(texte)
    }
}

// MARK: - Délégués

extension TourneeCarPlay: CPMapTemplateDelegate {
    // Pincer pour zoomer (écrans de voiture multitouch, iOS 26), en 2D comme en 3D.
    @available(iOS 26.0, *)
    func mapTemplateDidBeginZoomGesture(_ mapTemplate: CPMapTemplate) {
        pincement = true
        distanceBase = (trajet != nil && session == nil) ? vue.carte.camera.centerCoordinateDistance : distanceCam
    }

    @available(iOS 26.0, *)
    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdateZoomGestureWithCenter center: CGPoint, scale: CGFloat, velocity: CGFloat) {
        pincer(scale)
    }

    @available(iOS 26.0, *)
    func mapTemplate(_ mapTemplate: CPMapTemplate, didEndZoomGestureWithVelocity velocity: CGFloat) {
        pincement = false
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        demarrer(trip)
    }

    func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        terminerGuidage(annule: false)
    }
}

extension TourneeCarPlay: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 80 else { return }
        dernierePos = l
        // cap seulement en roulant franchement (au-delà de 9 km/h) : à l'arrêt, le GPS donne un cap au hasard
        if l.course >= 0 && l.speed > 2.5 && (l.courseAccuracy < 0 || l.courseAccuracy < 25) { capPointeur = l.course }
        orienterPointeur(vue.carte)
        if vueTableau.isViewLoaded { orienterPointeur(vueTableau.carte) }
        suivreCamera(l)
        suivreGuidage(l)
    }
}

extension TourneeCarPlay: MKMapViewDelegate {
    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let l = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let r = MKPolylineRenderer(polyline: l)
        r.strokeColor = UIColor(red: 0.184, green: 0.435, blue: 0.929, alpha: 1)  // bleu du tracé, comme sur le téléphone
        r.lineWidth = 8
        r.lineCap = .round
        r.lineJoin = .round
        return r
    }

    /// Position : la flèche de Domicile à la place du rond bleu d'Apple.
    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation is MKUserLocation else { return nil }
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: "moi") ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "moi")
        v.annotation = annotation
        v.image = pointeurDomicile()
        v.canShowCallout = false
        v.zPriority = .max
        v.transform = CGAffineTransform(rotationAngle: CGFloat((capPointeur - mapView.camera.heading) * .pi / 180))
        return v
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        orienterPointeur(mapView)
    }

    /// La flèche pointe dans le sens de la marche, quelle que soit l'orientation de la carte.
    func orienterPointeur(_ carte: MKMapView) {
        guard let v = carte.view(for: carte.userLocation) else { return }
        v.transform = CGAffineTransform(rotationAngle: CGFloat((capPointeur - carte.camera.heading) * .pi / 180))
    }
}

extension TourneeCarPlay: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if !synthesizer.isSpeaking {
            if let f = apresParole { apresParole = nil; f(); return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
