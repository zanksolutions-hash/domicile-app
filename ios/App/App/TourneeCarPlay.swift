// CarPlay de Domicile : carte Apple, tournée restante et guidage vocal sur l'écran de la voiture.
// Les patients viennent de la partie web (module CarPlayTournee) et restent sur l'iPhone.
// Seules des coordonnées partent chez Apple pour calculer l'itinéraire (MKDirections), jamais un nom.
import UIKit
import CarPlay
import MapKit
import AVFoundation
import Capacitor

// MARK: - Patient de la tournée

struct PatientCar: Codable, Equatable {
    var id: String
    var nom: String
    var adresse: String
    var lat: Double
    var lon: Double
    var tel: String
    var urgent: Bool

    var coord: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

// MARK: - Contrôleur de la vue web avec le module CarPlay

class DomicileBridgeViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(CarPlayTourneePlugin())
    }
}

// MARK: - Module appelé depuis la partie web

@objc(CarPlayTourneePlugin)
public class CarPlayTourneePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "CarPlayTourneePlugin"
    public let jsName = "CarPlayTournee"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "maj", returnType: CAPPluginReturnPromise)
    ]

    override public func load() {
        TourneeCarPlay.shared.plugin = self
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
                              urgent: d["urgent"] as? Bool ?? false)
        }
        DispatchQueue.main.async {
            TourneeCarPlay.shared.majPatients(liste)
            call.resolve()
        }
    }

    func visiteFaite(_ id: String) {
        notifyListeners("visite", data: ["id": id])
    }
}

// MARK: - Scène CarPlay

class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController,
                                  to window: CPWindow) {
        TourneeCarPlay.shared.connecter(interfaceController, window: window)
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        TourneeCarPlay.shared.deconnecter()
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
        view.addSubview(carte)
    }
}

// MARK: - Tournée et guidage

final class TourneeCarPlay: NSObject {
    static let shared = TourneeCarPlay()

    weak var plugin: CarPlayTourneePlugin?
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
    private var horsRoute = 0
    private var recalcul = false
    private var traceRoute: MKPolyline?
    private var marqueur: MKPointAnnotation?

    private let voix = AVSpeechSynthesizer()
    private let cleSauvegarde = "domicile-carplay-patients"

    override init() {
        super.init()
        if let d = UserDefaults.standard.data(forKey: cleSauvegarde),
           let l = try? JSONDecoder().decode([PatientCar].self, from: d) {
            patients = l
        }
        position.delegate = self
        position.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        position.activityType = .automotiveNavigation
        voix.delegate = self
    }

    // MARK: Données venant du téléphone

    func majPatients(_ l: [PatientCar]) {
        patients = l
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
        modele = m
        majBoutons()
        ic.setRootTemplate(m, animated: false, completion: nil)

        position.requestWhenInUseAuthorization()
        position.startUpdatingLocation()
        vue.carte.setUserTrackingMode(.follow, animated: false)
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
        let tournee = CPBarButton(title: "Tournée") { [weak self] _ in self?.montrerListe() }
        if session != nil {
            let fin = CPBarButton(title: "Arrêter") { [weak self] _ in self?.terminerGuidage(annule: true) }
            m.leadingNavigationBarButtons = [tournee]
            m.trailingNavigationBarButtons = [fin]
        } else {
            m.leadingNavigationBarButtons = [tournee]
            if let p = patients.first {
                let suivant = CPBarButton(title: "Suivant") { [weak self] _ in self?.choisir(p) }
                m.trailingNavigationBarButtons = [suivant]
            } else {
                m.trailingNavigationBarButtons = []
            }
        }
        m.mapButtons = [
            boutonCarte("location.fill") { [weak self] in self?.recentrer() },
            boutonCarte("plus.magnifyingglass") { [weak self] in self?.zoomer(0.5) },
            boutonCarte("minus.magnifyingglass") { [weak self] in self?.zoomer(2) }
        ]
    }

    private func boutonCarte(_ symbole: String, _ action: @escaping () -> Void) -> CPMapButton {
        let b = CPMapButton { _ in action() }
        b.image = UIImage(systemName: symbole)
        return b
    }

    private func recentrer() {
        vue.carte.setUserTrackingMode(session != nil ? .followWithHeading : .follow, animated: true)
    }

    private func zoomer(_ facteur: Double) {
        let cam = vue.carte.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = min(max(cam.centerCoordinateDistance * facteur, 150), 200_000)
        vue.carte.setCamera(cam, animated: true)
    }

    // MARK: Liste de la tournée

    private func sectionsListe() -> [CPListSection] {
        if patients.isEmpty {
            let vide = CPListItem(text: "Aucun patient à voir", detailText: "Préparez la tournée sur l'iPhone.")
            return [CPListSection(items: [vide])]
        }
        let max = CPListTemplate.maximumItemCount
        let items: [CPListItem] = patients.prefix(max).enumerated().map { i, p in
            let titre = "\(i + 1). \(p.nom)" + (p.urgent ? " · urgent" : "")
            let item = CPListItem(text: titre, detailText: p.adresse)
            item.handler = { [weak self] _, fini in
                self?.choisir(p)
                fini()
            }
            return item
        }
        return [CPListSection(items: items)]
    }

    private func montrerListe() {
        guard let ic = interface else { return }
        let l = CPListTemplate(title: "Tournée", sections: sectionsListe())
        listeAffichee = l
        ic.pushTemplate(l, animated: true, completion: nil)
    }

    // MARK: Aperçu de l'itinéraire

    private func choisir(_ p: PatientCar) {
        guard let ic = interface, let m = modele else { return }
        if ic.templates.count > 1 { ic.popToRootTemplate(animated: true, completion: nil) }
        listeAffichee = nil
        if session != nil { terminerGuidage(annule: true) }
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
            dest.name = p.nom
            let choix = CPRouteChoice(summaryVariants: [self.resume(r)],
                                      additionalInformationVariants: [p.adresse],
                                      selectionSummaryVariants: [p.nom])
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
        CPTravelEstimates(distanceRemaining: Measurement(value: max(0, metres), unit: UnitLength.meters),
                          timeRemaining: max(0, secondes))
    }

    private func dessiner(_ r: MKRoute, _ p: PatientCar) {
        let c = vue.carte
        if let t = traceRoute { c.removeOverlay(t) }
        if let m = marqueur { c.removeAnnotation(m) }
        traceRoute = r.polyline
        c.addOverlay(r.polyline, level: .aboveRoads)
        let a = MKPointAnnotation()
        a.coordinate = p.coord
        a.title = p.nom
        marqueur = a
        c.addAnnotation(a)
        if session == nil {
            c.setVisibleMapRect(r.polyline.boundingMapRect,
                                edgePadding: UIEdgeInsets(top: 60, left: 60, bottom: 60, right: 60),
                                animated: true)
        }
    }

    private func effacerTrace() {
        if let t = traceRoute { vue.carte.removeOverlay(t) }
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
        vue.carte.setUserTrackingMode(.followWithHeading, animated: true)
        if let e = etapes.first { parler(e.instructions.isEmpty ? "C'est parti." : e.instructions) }
        afficherEtape()
    }

    private func construireManoeuvres() {
        manoeuvres = etapes.map { e in
            let mn = CPManeuver()
            let texte = e.instructions.isEmpty ? "Continuer" : e.instructions
            mn.instructionVariants = [texte]
            if let img = UIImage(systemName: symbole(texte)) {
                mn.symbolImage = img
            }
            mn.initialTravelEstimates = estimation(e.distance, 0)
            return mn
        }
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
        s.upcomingManeuvers = Array(manoeuvres[etapeIdx..<min(etapeIdx + 2, manoeuvres.count)])
        annonceProche = false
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
            if !e.instructions.isEmpty && e.distance > 400 { parler(e.instructions) }
            reste = pos.distance(from: dernierPoint(e.polyline))
        }
        let e = etapes[etapeIdx]
        if !annonceProche && reste < seuilAnnonce(pos.speed) && !e.instructions.isEmpty && etapeIdx > 0 {
            annonceProche = true
            parler("Dans \(arrondi(reste)) mètres, \(premiereLettreMin(e.instructions))")
        }

        session?.updateEstimates(estimation(reste, 0), for: manoeuvres[etapeIdx])
        let apres = etapes[(etapeIdx + 1)...].reduce(0) { $0 + $1.distance }
        let total = reste + apres
        let temps = r.distance > 0 ? r.expectedTravelTime * total / r.distance : 0
        modele?.updateEstimates(estimation(total, temps), for: t)
    }

    private func seuilAnnonce(_ vitesse: CLLocationSpeed) -> Double {
        vitesse > 22 ? 600 : vitesse > 14 ? 300 : 150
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
            self.parler("Nouvel itinéraire.")
        }
    }

    private func arrivee() {
        guard let p = cible, let m = modele else { return }
        session?.finishTrip()
        session = nil
        parler("Vous êtes arrivé chez \(p.nom).")
        let fait = CPAlertAction(title: "Visite faite", style: .default) { [weak self] _ in
            m.dismissNavigationAlert(animated: true, completion: { _ in })
            self?.marquerFaite(p)
        }
        let fermer = CPAlertAction(title: "Fermer", style: .cancel) { _ in
            m.dismissNavigationAlert(animated: true, completion: { _ in })
        }
        let a = CPNavigationAlert(titleVariants: ["Arrivé chez \(p.nom)"],
                                  subtitleVariants: [p.adresse],
                                  image: nil,
                                  primaryAction: fait,
                                  secondaryAction: fermer,
                                  duration: 0)
        m.present(navigationAlert: a, animated: true)
        terminerGuidage(annule: false)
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
        vue.carte.setUserTrackingMode(.follow, animated: true)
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

    private func parler(_ texte: String) {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        let u = AVSpeechUtterance(string: texte)
        u.voice = AVSpeechSynthesisVoice(language: "fr-BE") ?? AVSpeechSynthesisVoice(language: "fr-FR")
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        voix.speak(u)
    }
}

// MARK: - Délégués

extension TourneeCarPlay: CPMapTemplateDelegate {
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
        suivreGuidage(l)
    }
}

extension TourneeCarPlay: MKMapViewDelegate {
    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let l = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let r = MKPolylineRenderer(polyline: l)
        r.strokeColor = UIColor(red: 0.18, green: 0.62, blue: 0.36, alpha: 1)
        r.lineWidth = 8
        r.lineCap = .round
        r.lineJoin = .round
        return r
    }
}

extension TourneeCarPlay: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if !synthesizer.isSpeaking {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
