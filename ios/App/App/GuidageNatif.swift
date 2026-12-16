// Guidage de Domicile entièrement calculé sur l'iPhone : position (aussi écran verrouillé), itinéraire Apple,
// consignes, voix du téléphone, recalcul, simulation, panneaux natifs posés sur la carte.
// La page web ne fait que lancer le guidage et recevoir « arrêté », « visite faite » ou « patient suivant ».
// Aucun nom de patient ne part vers Apple : seulement des coordonnées.
import UIKit
import MapKit
import CoreLocation
import AVFoundation

// MARK: - Étape de l'itinéraire

struct EtapeGuidage {
    let texte: String
    let debut: Double      // distance le long du tracé où se trouve la manœuvre (m)
    let genre: String      // depart, tourne, leger, franc, demitour, rondpoint, sortie, droit, arrivee
    let cote: Int          // -1 gauche, 1 droite, 0 aucun
    let rue: String
}

// MARK: - Options venues de la page

struct OptionsGuidage {
    var dest = CLLocationCoordinate2D()
    var id = ""
    var titre = ""
    var nom = ""
    var adresse = ""
    var tel = ""
    var qui = ""
    var fem = false
    var suivant = false
    var peutFaire = false
    var plat = false
    var nord = false
    var voix = "tout"
    var vitesse = true
    var sansAutoroute = false
    var simulation = false
    /// guidage vers une borne de recharge (arrêt glissé avant le patient)
    var borne = false
    /// secondes à ajouter après la borne (charge + trajet jusqu'au patient), pour le SMS
    var apres: Double = 0
}

// MARK: - Voix du téléphone

final class VoixGuidage: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var voix: AVSpeechSynthesisVoice? { VoixGuidage.meilleure() }

    /// Voix française la plus naturelle du téléphone : Premium, puis Améliorée (à télécharger dans
    /// Réglages › Accessibilité › Contenu énoncé › Voix), jamais les voix fantaisie (Eloquence, Grand-mère…).
    static func meilleure() -> AVSpeechSynthesisVoice? {
        let l = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("fr") && !$0.identifier.lowercased().contains("eloquence")
                && !$0.identifier.contains("speech.synthesis.voice")
        }
        func note(_ v: AVSpeechSynthesisVoice) -> Int {
            let q = v.quality.rawValue * 10
            return q + (v.language == "fr-FR" ? 3 : v.language == "fr-BE" ? 2 : 0)
        }
        return l.max { note($0) < note($1) } ?? AVSpeechSynthesisVoice(language: "fr-FR")
    }

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Texte prononcé : routes numérotées détachées (N563 → N 563).
    private func parle(_ t: String) -> String {
        var s = t
        if let r = try? NSRegularExpression(pattern: "\\b([NAREB])(\\d+)\\b") {
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1 $2")
        }
        return s
    }

    func dire(_ t: String) {
        guard !t.isEmpty else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let texte = parle(t)
        // voix naturelle de l'appli ; la voix d'Apple si elle n'est pas prête à temps
        VoixNaturelle.shared.dire(texte, repli: { [weak self] in
            guard let self = self else { return }
            let u = AVSpeechUtterance(string: texte)
            u.voice = self.voix
            u.rate = AVSpeechUtteranceDefaultSpeechRate
            u.volume = 1
            self.synth.speak(u)
        }, fin: { [weak self] in
            if self?.synth.isSpeaking != true {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        })
    }

    func taire() {
        VoixNaturelle.shared.taire()
        synth.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        if !s.isSpeaking { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}

// MARK: - Panneaux natifs

/// Vue posée sur toute la carte : seuls ses panneaux et boutons reçoivent les touchers, le reste va à la carte.
final class PanneauGuidage: UIView {
    let haut = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
    let qui = UILabel()
    let icone = UIImageView()
    let dist = UILabel()
    let consigne = UILabel()
    let puis = UILabel()
    let bas = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialLight))
    let eta = UILabel()
    let sous = UILabel()
    let stop = UIButton(type: .system)
    let fait = UIButton(type: .system)
    let rue = UILabel()
    let vitesse = UILabel()
    let bVue = UIButton(type: .system)
    let bVoix = UIButton(type: .system)
    let bEnsemble = UIButton(type: .system)
    let bSuivant = UIButton(type: .system)
    let bBorne = UIButton(type: .system)
    let note = UILabel()
    let bRecentrer = UIButton(type: .system)
    let bTel = UIButton(type: .system)
    let bSms = UIButton(type: .system)

    static let vert = UIColor(red: 0.184, green: 0.62, blue: 0.267, alpha: 1)
    static let vertTexte = UIColor(red: 0.122, green: 0.478, blue: 0.204, alpha: 1)
    static let rouge = UIColor(red: 0.898, green: 0.282, blue: 0.302, alpha: 1)
    static let bleu = UIColor(red: 0.184, green: 0.435, blue: 0.929, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .light
        construire()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non utilisé") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        for v in subviews where !v.isHidden && v.alpha > 0.01 && v.isUserInteractionEnabled {
            if v.frame.contains(point) { return true }
        }
        return false
    }

    private func rond(_ b: UIButton, _ symbole: String?, fond: UIColor = UIColor.white.withAlphaComponent(0.92), encre: UIColor = .label) {
        b.translatesAutoresizingMaskIntoConstraints = false
        b.backgroundColor = fond
        b.tintColor = encre
        b.layer.cornerRadius = 24
        b.layer.shadowColor = UIColor.black.cgColor
        b.layer.shadowOpacity = 0.2
        b.layer.shadowRadius = 6
        b.layer.shadowOffset = CGSize(width: 0, height: 3)
        if let s = symbole {
            b.setImage(UIImage(systemName: s, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)), for: .normal)
        }
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 48), b.heightAnchor.constraint(equalToConstant: 48)])
    }

    private func construire() {
        let g = safeAreaLayoutGuide

        // panneau du haut : consigne
        haut.translatesAutoresizingMaskIntoConstraints = false
        haut.layer.cornerRadius = 22
        haut.clipsToBounds = true
        addSubview(haut)
        qui.font = .systemFont(ofSize: 14, weight: .semibold)
        qui.textColor = UIColor.white.withAlphaComponent(0.75)
        icone.tintColor = UIColor(red: 0.482, green: 0.878, blue: 0.541, alpha: 1)
        icone.contentMode = .scaleAspectFit
        icone.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 40, weight: .bold)
        dist.font = .systemFont(ofSize: 30, weight: .semibold)
        dist.textColor = .white
        dist.adjustsFontSizeToFitWidth = true
        consigne.font = .systemFont(ofSize: 17, weight: .regular)
        consigne.textColor = .white
        consigne.numberOfLines = 2
        puis.font = .systemFont(ofSize: 14, weight: .medium)
        puis.textColor = UIColor.white.withAlphaComponent(0.85)
        puis.isHidden = true
        let textes = UIStackView(arrangedSubviews: [dist, consigne])
        textes.axis = .vertical
        textes.spacing = 2
        let ligne = UIStackView(arrangedSubviews: [icone, textes])
        ligne.spacing = 14
        ligne.alignment = .center
        let pile = UIStackView(arrangedSubviews: [qui, ligne, puis])
        pile.axis = .vertical
        pile.spacing = 8
        pile.translatesAutoresizingMaskIntoConstraints = false
        haut.contentView.addSubview(pile)
        NSLayoutConstraint.activate([
            icone.widthAnchor.constraint(equalToConstant: 52),
            icone.heightAnchor.constraint(equalToConstant: 52),
            haut.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            haut.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            haut.leadingAnchor.constraint(greaterThanOrEqualTo: g.leadingAnchor, constant: 10),
            haut.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            pile.topAnchor.constraint(equalTo: haut.contentView.topAnchor, constant: 14),
            pile.bottomAnchor.constraint(equalTo: haut.contentView.bottomAnchor, constant: -14),
            pile.leadingAnchor.constraint(equalTo: haut.contentView.leadingAnchor, constant: 18),
            pile.trailingAnchor.constraint(equalTo: haut.contentView.trailingAnchor, constant: -18)
        ])
        let large = haut.widthAnchor.constraint(equalTo: g.widthAnchor, constant: -20)
        large.priority = .defaultHigh
        large.isActive = true

        // panneau du bas : arrivée prévue, arrêter, visite faite
        bas.translatesAutoresizingMaskIntoConstraints = false
        bas.layer.cornerRadius = 26
        bas.clipsToBounds = true
        addSubview(bas)
        eta.font = .systemFont(ofSize: 25, weight: .semibold)
        eta.textColor = Self.vertTexte
        eta.adjustsFontSizeToFitWidth = true
        sous.font = .systemFont(ofSize: 14.5)
        sous.textColor = .label
        sous.numberOfLines = 2
        stop.setTitle("Arrêter", for: .normal)
        stop.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        stop.setTitleColor(.white, for: .normal)
        stop.backgroundColor = Self.rouge
        stop.layer.cornerRadius = 25
        stop.contentEdgeInsets = UIEdgeInsets(top: 0, left: 22, bottom: 0, right: 22)
        fait.setTitle("Visite faite", for: .normal)
        fait.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        fait.setTitleColor(.white, for: .normal)
        fait.backgroundColor = Self.vert
        fait.layer.cornerRadius = 25
        fait.isHidden = true
        let infos = UIStackView(arrangedSubviews: [eta, sous])
        infos.axis = .vertical
        infos.spacing = 2
        let rang = UIStackView(arrangedSubviews: [infos, stop])
        rang.spacing = 12
        rang.alignment = .center
        let pileBas = UIStackView(arrangedSubviews: [rang, fait])
        pileBas.axis = .vertical
        pileBas.spacing = 10
        pileBas.translatesAutoresizingMaskIntoConstraints = false
        bas.contentView.addSubview(pileBas)
        stop.setContentHuggingPriority(.required, for: .horizontal)
        stop.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            stop.heightAnchor.constraint(equalToConstant: 50),
            fait.heightAnchor.constraint(equalToConstant: 50),
            bas.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -6),
            bas.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            bas.leadingAnchor.constraint(greaterThanOrEqualTo: g.leadingAnchor, constant: 10),
            bas.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
            pileBas.topAnchor.constraint(equalTo: bas.contentView.topAnchor, constant: 12),
            pileBas.bottomAnchor.constraint(equalTo: bas.contentView.bottomAnchor, constant: -12),
            pileBas.leadingAnchor.constraint(equalTo: bas.contentView.leadingAnchor, constant: 18),
            pileBas.trailingAnchor.constraint(equalTo: bas.contentView.trailingAnchor, constant: -12)
        ])
        let largeBas = bas.widthAnchor.constraint(equalTo: g.widthAnchor, constant: -20)
        largeBas.priority = .defaultHigh
        largeBas.isActive = true

        // boutons de droite
        rond(bVue, nil)
        bVue.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        rond(bVoix, "speaker.wave.2.fill")
        rond(bEnsemble, "point.topleft.down.curvedto.point.bottomright.up")
        rond(bSuivant, "forward.end.fill")
        rond(bBorne, "bolt.car")
        rond(bRecentrer, "location.north.fill", fond: Self.bleu, encre: .white)
        bRecentrer.isHidden = true
        let droite = UIStackView(arrangedSubviews: [bVue, bVoix, bEnsemble, bBorne, bSuivant, bRecentrer])
        droite.axis = .vertical
        droite.spacing = 10
        droite.translatesAutoresizingMaskIntoConstraints = false
        addSubview(droite)

        // boutons de gauche : appel, SMS, vitesse
        rond(bTel, "phone.fill", fond: Self.vert, encre: .white)
        rond(bSms, "message.fill")
        vitesse.translatesAutoresizingMaskIntoConstraints = false
        vitesse.backgroundColor = UIColor.white.withAlphaComponent(0.92)
        vitesse.layer.cornerRadius = 26
        vitesse.clipsToBounds = true
        vitesse.textAlignment = .center
        vitesse.numberOfLines = 2
        vitesse.isHidden = true
        NSLayoutConstraint.activate([vitesse.widthAnchor.constraint(equalToConstant: 52), vitesse.heightAnchor.constraint(equalToConstant: 52)])
        let gauche = UIStackView(arrangedSubviews: [bTel, bSms, vitesse])
        gauche.axis = .vertical
        gauche.spacing = 10
        gauche.alignment = .center
        gauche.translatesAutoresizingMaskIntoConstraints = false
        addSubview(gauche)

        // rue actuelle
        rue.translatesAutoresizingMaskIntoConstraints = false
        rue.backgroundColor = Self.bleu
        rue.textColor = .white
        rue.font = .systemFont(ofSize: 14, weight: .semibold)
        rue.textAlignment = .center
        rue.layer.cornerRadius = 15
        rue.clipsToBounds = true
        rue.isHidden = true
        rue.isUserInteractionEnabled = false
        addSubview(rue)

        // message bref (bornes trouvées…)
        note.translatesAutoresizingMaskIntoConstraints = false
        note.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        note.textColor = .white
        note.font = .systemFont(ofSize: 14, weight: .semibold)
        note.textAlignment = .center
        note.layer.cornerRadius = 15
        note.clipsToBounds = true
        note.isHidden = true
        note.isUserInteractionEnabled = false
        addSubview(note)

        NSLayoutConstraint.activate([
            droite.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -12),
            droite.bottomAnchor.constraint(equalTo: bas.topAnchor, constant: -14),
            gauche.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 12),
            gauche.bottomAnchor.constraint(equalTo: bas.topAnchor, constant: -14),
            rue.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            rue.bottomAnchor.constraint(equalTo: bas.topAnchor, constant: -16),
            rue.heightAnchor.constraint(equalToConstant: 30),
            rue.widthAnchor.constraint(lessThanOrEqualTo: g.widthAnchor, constant: -150),
            note.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            note.bottomAnchor.constraint(equalTo: rue.topAnchor, constant: -10),
            note.heightAnchor.constraint(equalToConstant: 30),
            note.widthAnchor.constraint(lessThanOrEqualTo: g.widthAnchor, constant: -150)
        ])
    }

    func montrerRue(_ t: String) {
        rue.text = t.isEmpty ? nil : "   \(t)   "
        rue.isHidden = t.isEmpty
    }

    private var tNote = 0
    func montrerNote(_ t: String) {
        tNote += 1
        let n = tNote
        note.text = "   \(t)   "
        note.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if self?.tNote == n { self?.note.isHidden = true }
        }
    }

    func montrerVitesse(_ kmh: Int?) {
        guard let v = kmh else { vitesse.isHidden = true; return }
        let a = NSMutableAttributedString(string: "\(v)\n", attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 19, weight: .semibold), .foregroundColor: UIColor.label])
        a.append(NSAttributedString(string: "km/h", attributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.secondaryLabel]))
        vitesse.attributedText = a
        vitesse.isHidden = false
    }

    func montrerVue(plat: Bool) { bVue.setTitle(plat ? "2D" : "3D", for: .normal) }

    func montrerVoix(_ on: Bool) {
        bVoix.setImage(UIImage(systemName: on ? "speaker.wave.2.fill" : "speaker.slash.fill",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)), for: .normal)
        bVoix.tintColor = on ? .label : .secondaryLabel
    }
}

// MARK: - Moteur

final class Guidage: NSObject, CLLocationManagerDelegate {
    weak var plugin: CarteNativePlugin?
    private let carte: CarteNativeVue
    private let panneau: PanneauGuidage
    private var o: OptionsGuidage
    private let gps = CLLocationManager()
    private let voix = VoixGuidage()

    // itinéraire
    private var coords: [CLLocationCoordinate2D] = []
    private var cum: [Double] = []
    private var long: Double = 0
    private var duree: Double = 0
    private var etapes: [EtapeGuidage] = []
    private var enCalcul = false
    private var tCalcul = Date.distantPast
    private var hors = 0
    private var premier = true

    // suivi
    private var suivi = true
    private var tGeste: Date?
    private var derniere: CLLocation?
    private var tDerniere = Date()
    private var annonce: [Int: Int] = [:]
    private var etapeAff = -1
    private var fini = false
    private var arrete = false
    /// cap de la flèche gardé tant qu'on ne roule pas franchement
    private var capTenu: Double?

    // simulation
    private var minuterie: Timer?
    private var simDepart: CLLocationCoordinate2D?
    private var simD: Double = 0
    private var simCoords: [CLLocationCoordinate2D] = []

    init(plugin: CarteNativePlugin, carte: CarteNativeVue, hote: UIView, options: OptionsGuidage) {
        self.plugin = plugin
        self.carte = carte
        self.o = options
        self.panneau = PanneauGuidage(frame: hote.bounds)
        super.init()
        panneau.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hote.addSubview(panneau)
        (hote as? WebCarte)?.panneau = panneau
        brancher()
    }

    // MARK: Démarrage et fin

    func demarrer() {
        VoixNaturelle.shared.preparer()
        UIApplication.shared.isIdleTimerDisabled = true
        panneau.qui.text = (o.simulation ? "Simulation · " : "") + o.titre
        consigne("Recherche de votre position…", "", nil)
        panneau.eta.text = "Guidage"
        panneau.sous.text = o.simulation ? "Trajet fictif, sans rouler" : ""
        panneau.montrerVue(plat: o.plat)
        panneau.montrerVoix(voixOn)
        panneau.bSuivant.isHidden = !o.suivant || o.borne
        panneau.bBorne.isHidden = o.borne
        carte.surRepere = { [weak self] id in self?.toucheRepere(id) ?? false }
        let tel = !o.tel.isEmpty
        panneau.bTel.alpha = tel ? 1 : 0.4
        panneau.bSms.alpha = tel ? 1 : 0.4
        panneau.bTel.isEnabled = tel
        panneau.bSms.isEnabled = tel

        carte.retirer(["g-dest"])
        carte.repere(id: "g-dest", coord: o.dest, genre: "pin", texte: "", rotation: nil, visible: true, cliquable: false)
        carte.pointsInteret(false)
        carte.surGeste = { [weak self] in self?.geste() }
        carte.suivre(actif: true, plat: o.plat, nord: o.nord, marges: marges(), fleche: nil)
        carte.viser(centre: o.dest, zoom: 14, cap: 0, inclinaison: 0, marges: .zero, duree: 0)
        if voixOn { voix.dire("Guidage lancé") }

        gps.delegate = self
        gps.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        gps.activityType = .automotiveNavigation
        gps.distanceFilter = kCLDistanceFilterNone
        gps.pausesLocationUpdatesAutomatically = false
        if gps.authorizationStatus == .notDetermined { gps.requestWhenInUseAuthorization() }
        if !o.simulation {
            gps.allowsBackgroundLocationUpdates = true
            gps.showsBackgroundLocationIndicator = true
        }
        gps.startUpdatingLocation()
        // CarPlay branché : la voiture guide (voix comprise), le téléphone revient à la liste des visites
        if TourneeCarPlay.shared.guidageTelephone(pourCarPlay()) {
            DispatchQueue.main.async { [weak self] in self?.arreter(etat: "carplay") }
            return
        }
        TourneeCarPlay.shared.surRelais = { [weak self] in self?.arreter(etat: "carplay") }
        if o.simulation {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let s = self, !s.arrete, s.simDepart == nil else { return }
                s.lancerSimulation(depuis: CLLocationCoordinate2D(latitude: s.o.dest.latitude - 0.018, longitude: s.o.dest.longitude))
            }
        }
    }

    /// Destination recopiée dans CarPlay (nom et confidentialité repris de la liste envoyée à CarPlay)
    private func pourCarPlay() -> PatientCar {
        let connu = TourneeCarPlay.shared.patients.first { $0.id == o.id }
        return PatientCar(id: o.id.isEmpty ? "telephone" : o.id,
                          nom: connu?.nom ?? (o.nom.isEmpty ? o.titre : o.nom),
                          adresse: o.adresse, lat: o.dest.latitude, lon: o.dest.longitude,
                          tel: o.tel, urgent: connu?.urgent ?? false, masque: connu?.masque ?? false,
                          note: connu?.note ?? "", creneau: connu?.creneau ?? "")
    }

    /// Arrête tout ; `etat` est renvoyé à la page (stop, fait, suivant) sauf si c'est elle qui a demandé l'arrêt.
    func arreter(etat: String?, extra: [String: Any] = [:]) {
        guard !arrete else { return }
        arrete = true
        TourneeCarPlay.shared.surRelais = nil
        TourneeCarPlay.shared.guidageTelephone(nil)
        gps.stopUpdatingLocation()
        gps.allowsBackgroundLocationUpdates = false
        minuterie?.invalidate()
        minuterie = nil
        voix.taire()
        UIApplication.shared.isIdleTimerDisabled = false
        carte.surGeste = nil
        carte.surRepere = nil
        carte.retirer(bornes.indices.map { "borne-\($0)" })
        carte.suivre(actif: false, plat: nil, nord: nil, marges: .zero, fleche: false)
        for id in ["g-halo", "g-bord", "g-trajet", "g-fait"] {
            carte.ligne(id: id, points: [], couleur: nil, largeur: nil, opacite: nil)
        }
        carte.retirer(["g-dest"])
        carte.pointsInteret(true)
        carte.viser(centre: nil, zoom: nil, cap: 0, inclinaison: 0, marges: .zero, duree: 0)
        (panneau.superview as? WebCarte)?.panneau = nil
        panneau.removeFromSuperview()
        if let e = etat {
            var d: [String: Any] = ["etat": e, "id": o.id]
            for (k, v) in extra { d[k] = v }
            plugin?.notifyListeners("guidage", data: d)
        }
    }

    // MARK: Boutons

    private func brancher() {
        panneau.stop.addTarget(self, action: #selector(toucheStop), for: .touchUpInside)
        panneau.fait.addTarget(self, action: #selector(toucheFait), for: .touchUpInside)
        panneau.bVue.addTarget(self, action: #selector(toucheVue), for: .touchUpInside)
        panneau.bVoix.addTarget(self, action: #selector(toucheVoix), for: .touchUpInside)
        panneau.bEnsemble.addTarget(self, action: #selector(toucheEnsemble), for: .touchUpInside)
        panneau.bSuivant.addTarget(self, action: #selector(toucheSuivant), for: .touchUpInside)
        panneau.bRecentrer.addTarget(self, action: #selector(toucheRecentrer), for: .touchUpInside)
        panneau.bTel.addTarget(self, action: #selector(toucheTel), for: .touchUpInside)
        panneau.bSms.addTarget(self, action: #selector(toucheSms), for: .touchUpInside)
        panneau.bBorne.addTarget(self, action: #selector(toucheBorne), for: .touchUpInside)
    }

    // MARK: Bornes de recharge (base de lieux d'Apple)

    private var bornes: [MKMapItem] = []
    private var cherche = false

    /// Montre les bornes proches de la position, du milieu du trajet et de l'arrivée ; un second appui les cache.
    @objc private func toucheBorne() {
        if !bornes.isEmpty {
            carte.retirer(bornes.indices.map { "borne-\($0)" })
            bornes = []
            panneau.bBorne.tintColor = .label
            recentrer()
            return
        }
        guard !cherche else { return }
        let ici = derniere?.coordinate ?? simDepart ?? o.dest
        var pts = [ici, o.dest]
        if coords.count > 2, long > 6000 {
            let a = derniere.map { projeter($0.coordinate).al } ?? 0
            if let m = point(al: a + (long - a) / 2) { pts.append(m) }
        }
        cherche = true
        panneau.montrerNote("Recherche des bornes…")
        CarteNativePlugin.chercherBornes(autour: pts, rayon: 3000) { [weak self] l in
            guard let s = self, !s.arrete else { return }
            s.cherche = false
            let pos = CLLocation(latitude: ici.latitude, longitude: ici.longitude)
            let dest = CLLocation(latitude: s.o.dest.latitude, longitude: s.o.dest.longitude)
            func detour(_ it: MKMapItem) -> Double {
                let b = CLLocation(latitude: it.placemark.coordinate.latitude, longitude: it.placemark.coordinate.longitude)
                return pos.distance(from: b) + b.distance(from: dest) - pos.distance(from: dest)
            }
            s.bornes = Array(l.sorted { detour($0) < detour($1) }.prefix(8))
            guard !s.bornes.isEmpty else {
                s.panneau.montrerNote("Aucune borne trouvée près du trajet")
                return
            }
            for (i, it) in s.bornes.enumerated() {
                s.carte.repere(id: "borne-\(i)", coord: it.placemark.coordinate, genre: "borne", texte: "", rotation: nil, visible: true, cliquable: true)
            }
            s.panneau.bBorne.tintColor = PanneauGuidage.vert
            s.panneau.montrerNote(s.bornes.count == 1 ? "1 borne : touchez-la" : "\(s.bornes.count) bornes : touchez-en une")
            s.suivi = false
            s.tGeste = Date()
            s.panneau.bRecentrer.isHidden = false
            s.carte.cadrer(s.bornes.map { $0.placemark.coordinate } + [ici, s.o.dest],
                           marges: UIEdgeInsets(top: 210, left: 70, bottom: 230, right: 80), unSeul: false, duree: 1)
        }
    }

    /// Point du tracé à une distance donnée depuis le départ.
    private func point(al: Double) -> CLLocationCoordinate2D? {
        guard coords.count > 1 else { return nil }
        for i in 1..<coords.count where cum[i] >= al { return coords[i] }
        return coords.last
    }

    /// Touche d'une borne : durée de l'arrêt, puis la page glisse l'arrêt avant le patient et relance le guidage.
    private func toucheRepere(_ id: String) -> Bool {
        guard id.hasPrefix("borne-"), let i = Int(id.dropFirst(6)), i < bornes.count else { return false }
        let it = bornes[i]
        let c = it.placemark.coordinate
        let ici = derniere?.coordinate ?? o.dest
        let km = CLLocation(latitude: ici.latitude, longitude: ici.longitude).distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) / 1000
        let nom = it.name ?? "Borne de recharge"
        let a = UIAlertController(title: nom, message: String(format: "À %.1f km. Combien de temps pour recharger ?", km).replacingOccurrences(of: ".", with: ","), preferredStyle: .actionSheet)
        for m in [15, 30, 45] {
            a.addAction(UIAlertAction(title: "Arrêt de \(m) min", style: .default) { [weak self] _ in self?.choisirBorne(it, minutes: m) })
        }
        a.addAction(UIAlertAction(title: "Annuler", style: .cancel))
        if let p = a.popoverPresentationController { p.sourceView = panneau; p.sourceRect = CGRect(x: panneau.bounds.midX, y: panneau.bounds.midY, width: 1, height: 1) }
        plugin?.bridge?.viewController?.present(a, animated: true)
        return true
    }

    private func choisirBorne(_ it: MKMapItem, minutes: Int) {
        let c = it.placemark.coordinate
        let nom = it.name ?? "Borne de recharge"
        let ici = derniere?.coordinate ?? o.dest
        // heure d'arrivée estimée chez le patient : vers la borne, charge, puis borne → patient (à vol d'oiseau × 1,3, 40 km/h)
        let pos = CLLocation(latitude: ici.latitude, longitude: ici.longitude), b = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let dest = CLLocation(latitude: o.dest.latitude, longitude: o.dest.longitude)
        let route = (pos.distance(from: b) + b.distance(from: dest)) * 1.3 / 11.1
        let arrivee = Date().addingTimeInterval(route + Double(minutes) * 60)
        let tel = o.tel, qui = o.qui, fem = o.fem
        arreter(etat: "borne", extra: ["nom": nom, "lat": c.latitude, "lon": c.longitude, "charge": minutes])
        guard !tel.isEmpty, let vc = plugin?.bridge?.viewController else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_BE")
        f.dateFormat = "H 'h' mm"
        let arr = Date(timeIntervalSince1970: (arrivee.timeIntervalSince1970 / 300).rounded(.up) * 300)
        let texte = "Bonjour, \(qui) fait un arrêt pour recharger sa voiture. \(fem ? "Elle" : "Il") arrivera chez vous vers \(f.string(from: arr))."
        let q = UIAlertController(title: "Prévenir le patient ?", message: texte, preferredStyle: .alert)
        q.addAction(UIAlertAction(title: "Non", style: .cancel))
        q.addAction(UIAlertAction(title: "Envoyer un SMS", style: .default) { _ in
            let corps = texte.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let u = URL(string: "sms:\(tel)&body=\(corps)") { UIApplication.shared.open(u) }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { vc.present(q, animated: true) }
    }

    @objc private func toucheStop() { arreter(etat: "stop") }
    @objc private func toucheFait() { arreter(etat: "fait") }
    @objc private func toucheSuivant() { arreter(etat: "suivant") }

    @objc private func toucheVue() {
        o.plat.toggle()
        panneau.montrerVue(plat: o.plat)
        plugin?.notifyListeners("guidage", data: ["etat": "vue", "vue": o.plat ? "plat" : "relief"])
        recentrer()
    }

    private var voixOn: Bool { o.voix != "non" }

    @objc private func toucheVoix() {
        o.voix = voixOn ? "non" : "tout"
        panneau.montrerVoix(voixOn)
        plugin?.notifyListeners("guidage", data: ["etat": "voix", "voix": o.voix])
        if voixOn { voix.dire("Voix activée") } else { voix.taire() }
    }

    @objc private func toucheEnsemble() {
        guard coords.count > 1 else { return }
        suivi = false
        tGeste = Date()
        panneau.bRecentrer.isHidden = false
        carte.cadrer(coords, marges: UIEdgeInsets(top: 210, left: 50, bottom: 230, right: 80), unSeul: false, duree: 1)
    }

    @objc private func toucheRecentrer() { recentrer() }

    private func recentrer() {
        suivi = true
        tGeste = nil
        panneau.bRecentrer.isHidden = true
        carte.suivre(actif: true, plat: o.plat, nord: o.nord, marges: marges(), fleche: nil)
    }

    private func geste() {
        suivi = false
        tGeste = Date()
        panneau.bRecentrer.isHidden = false
    }

    @objc private func toucheTel() {
        guard !o.tel.isEmpty, let u = URL(string: "tel:\(o.tel)") else { return }
        UIApplication.shared.open(u)
    }

    @objc private func toucheSms() {
        guard !o.tel.isEmpty else { return }
        let t = o.borne ? "Bonjour, \(o.qui) fait un arrêt pour recharger sa voiture et arrivera chez vous dans environ \(minutesSms()) minutes."
            : fini ? "Bonjour, \(o.qui) est \(o.fem ? "arrivée" : "arrivé") devant chez vous."
            : "Bonjour, \(o.qui) arrive chez vous dans environ \(minutesSms()) minutes."
        let corps = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if let u = URL(string: "sms:\(o.tel)&body=\(corps)") { UIApplication.shared.open(u) }
    }

    private func minutesSms() -> Int {
        let s = restant().temps + (o.borne ? o.apres : 0)
        return max(5, Int((s / 300).rounded()) * 5)
    }

    private func marges() -> UIEdgeInsets {
        let h = panneau.bounds.height > 0 ? panneau.bounds.height : UIScreen.main.bounds.height
        let haut = (o.plat ? (o.nord ? 0.15 : 0.30) : 0.45) * h
        return UIEdgeInsets(top: haut, left: 0, bottom: 150, right: 0)
    }

    // MARK: Position

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, !arrete else { return }
        if o.simulation {
            if simDepart == nil {
                // trop loin du patient (testeur à l'étranger) : la voiture fictive part à 2 km de chez lui
                let loin = l.distance(from: CLLocation(latitude: o.dest.latitude, longitude: o.dest.longitude)) > 300_000
                lancerSimulation(depuis: loin ? CLLocationCoordinate2D(latitude: o.dest.latitude - 0.018, longitude: o.dest.longitude) : l.coordinate)
            }
            return
        }
        if l.horizontalAccuracy < 0 || l.horizontalAccuracy > 80 { return }
        traiter(l)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if derniere == nil, (error as? CLError)?.code == .denied {
            consigne("Position refusée", "Autorisez la position pour Domicile dans les réglages de l'iPhone.", nil)
        }
    }

    private func traiter(_ l: CLLocation) {
        guard !fini else { return }
        let maintenant = Date()
        let ecart = min(1.2, max(0.3, maintenant.timeIntervalSince(tDerniere)))
        let premiere = derniere == nil
        derniere = l
        tDerniere = maintenant
        let v = l.speed >= 0 ? l.speed : nil
        panneau.montrerVitesse(o.vitesse ? v.map { Int(($0 * 3.6).rounded()) } : nil)
        if !suivi, let t = tGeste, maintenant.timeIntervalSince(t) > 12 { recentrer() }

        guard coords.count > 1 else {
            let cap = (l.course >= 0 && (v ?? 0) > 1.5) ? l.course : capVers(l.coordinate, o.dest)
            carte.position(l.coordinate, cap: cap, vitesse: v ?? 0, duree: premiere ? 0 : ecart)
            if !enCalcul { calculer(depuis: l) }
            return
        }

        let p = projeter(l.coordinate)
        let sur = p.d <= 30
        // à l'arrêt ou au pas, la flèche garde son cap : le GPS dérive et la ferait tourner sans cesse
        let roule = (v ?? 0) > 2.5
        if premiere || roule || capTenu == nil {
            capTenu = sur ? p.cap : ((l.course >= 0 && roule) ? l.course : p.cap)
        }
        let cap = capTenu ?? p.cap
        carte.position(sur ? p.pt : l.coordinate, cap: cap, vitesse: v ?? 0, duree: premiere ? 0 : ecart)
        if sur {
            carte.avancer(id: "g-fait", fin: CGFloat(long > 0 ? p.al / long : 0))
        }

        // hors du trajet : nouveau calcul (au plus toutes les 6 s)
        if p.d > 40 {
            hors += 1
            if hors >= 2, !enCalcul, maintenant.timeIntervalSince(tCalcul) > 6 {
                consigne("Nouveau calcul…", "Vous avez quitté le trajet.", nil)
                calculer(depuis: l)
            }
            return
        }
        hors = 0

        let reste = max(0, long - p.al)
        if reste < 30 && p.d < 60 { arriver(); return }

        // prochaine manœuvre
        var k = etapes.count - 1
        for i in 1..<etapes.count where etapes[i].debut > p.al + 3 { k = i; break }
        let nx = etapes[k]
        let dn = max(0, nx.debut - p.al)
        let affD = dn < 1000 ? texteDistance(max(10, (dn / 10).rounded() * 10)) : texteDistance(dn)
        consigne(affD, nx.genre == "arrivee" ? "Vous arrivez à destination" : nx.texte, symbole(nx))
        if k + 1 < etapes.count, etapes[k + 1].debut - nx.debut < 300, etapes[k + 1].genre != "arrivee" || etapes[k + 1].debut - nx.debut < 150 {
            let s = etapes[k + 1]
            panneau.puis.text = "Puis  ·  " + (s.genre == "arrivee" ? "destination" : s.texte)
            panneau.puis.isHidden = false
        } else {
            panneau.puis.isHidden = true
        }
        panneau.montrerRue(k > 0 ? etapes[k - 1].rue : "")
        let r = restant(depuis: p.al)
        panneau.eta.text = texteDuree(r.temps)
        panneau.sous.text = texteDistance(reste) + " · arrivée " + heure(Date().addingTimeInterval(r.temps))
        annoncer(k, dn, v ?? 13)
        etapeAff = k
    }

    // MARK: Annonces vocales

    private static let paliers: [Double] = [200, 300, 400, 500, 800, 1000, 1500, 2000]

    private func annoncer(_ k: Int, _ dn: Double, _ v: Double) {
        guard voixOn, k < etapes.count else { return }
        let s = etapes[k]
        var pres = s.genre == "arrivee" ? "" : s.texte
        var puisDit = false
        if s.genre != "arrivee", k + 1 < etapes.count, etapes[k + 1].debut - s.debut < 150, etapes[k + 1].genre != "sortie" {
            let n = etapes[k + 1]
            pres += ", puis " + minuscule(n.genre == "arrivee" ? "Vous arrivez à destination" : n.texte)
            puisDit = true
        }
        let muet = s.genre == "droit" && !puisDit
        let seuilPres = max(45, min(130, v * 6))
        let voulu = min(2000, max(200, v * 22))
        var palier = Self.paliers.first { $0 >= voulu } ?? 2000
        let ecart = k > 0 ? s.debut - etapes[k - 1].debut : 1e9
        if ecart < palier + 60 { palier = Self.paliers.last { $0 < ecart - 60 } ?? 0 }

        if dn < seuilPres {
            if annonce[k] != 2 {
                annonce[k] = 2
                if puisDit { annonce[k + 1] = 1 }
                if !muet && !pres.isEmpty { voix.dire(pres) }
            }
        } else if o.voix == "tout", palier > 0, annonce[k] == nil, dn <= palier, dn > seuilPres + 40, !muet, s.genre != "arrivee" {
            annonce[k] = 1
            let d = dn > palier * 0.75 ? palier : max(50, (dn / 50).rounded() * 50)
            voix.dire("Dans \(distanceParlee(d)), " + minuscule(pres))
        }
    }

    private func distanceParlee(_ d: Double) -> String {
        if d >= 1000 {
            if d == 1000 { return "1 kilomètre" }
            if d == 1500 { return "un kilomètre et demi" }
            let km = d / 1000
            return (km == km.rounded() ? String(Int(km)) : String(format: "%.1f", km).replacingOccurrences(of: ".", with: ",")) + " kilomètres"
        }
        return "\(Int(d)) mètres"
    }

    private func minuscule(_ t: String) -> String {
        guard let c = t.first else { return t }
        return c.lowercased() + t.dropFirst()
    }

    // MARK: Arrivée

    private func arriver() {
        fini = true
        gps.stopUpdatingLocation()
        minuterie?.invalidate()
        minuterie = nil
        let cote = etapes.last?.cote ?? 0
        consigne("Vous êtes arrivé", o.nom, UIImage(systemName: "mappin.and.ellipse"))
        panneau.puis.isHidden = true
        panneau.montrerRue("")
        panneau.montrerVitesse(nil)
        panneau.eta.text = o.nom.isEmpty ? "Destination" : o.nom
        panneau.eta.textColor = .label
        panneau.sous.text = o.adresse
        panneau.stop.setTitle("Fermer", for: .normal)
        panneau.stop.backgroundColor = UIColor(white: 0.92, alpha: 1)
        panneau.stop.setTitleColor(.label, for: .normal)
        panneau.fait.isHidden = !o.peutFaire
        panneau.bRecentrer.isHidden = true
        panneau.bEnsemble.isHidden = true
        panneau.bBorne.isHidden = true
        if o.borne { panneau.fait.setTitle("Recharge finie", for: .normal) }
        carte.suivre(actif: false, plat: nil, nord: nil, marges: nil, fleche: nil)
        carte.viser(centre: o.dest, zoom: 17, cap: nil, inclinaison: 50,
                    marges: UIEdgeInsets(top: 160, left: 0, bottom: 200, right: 0), duree: 0.9)
        if voixOn {
            voix.dire("Vous êtes arrivé" + (cote > 0 ? ". La destination est sur votre droite" : cote < 0 ? ". La destination est sur votre gauche" : ""))
        }
    }

    // MARK: Itinéraire Apple

    private func calculer(depuis l: CLLocation) {
        enCalcul = true
        tCalcul = Date()
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: l.coordinate))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: o.dest))
        req.transportType = .automobile
        req.requestsAlternateRoutes = false
        if #available(iOS 16.0, *), o.sansAutoroute { req.highwayPreference = .avoid }
        MKDirections(request: req).calculate { [weak self] rep, _ in
            DispatchQueue.main.async {
                guard let s = self, !s.arrete else { return }
                s.enCalcul = false
                guard let r = rep?.routes.first else {
                    if s.coords.isEmpty { s.consigne("Itinéraire introuvable", "Vérifiez la connexion, un nouvel essai suit.", nil) }
                    s.tCalcul = Date().addingTimeInterval(-2)
                    return
                }
                s.prendre(r)
            }
        }
    }

    private func points(_ p: MKPolyline) -> [CLLocationCoordinate2D] {
        var c = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: p.pointCount)
        p.getCoordinates(&c, range: NSRange(location: 0, length: p.pointCount))
        return c
    }

    private func prendre(_ r: MKRoute) {
        let c = points(r.polyline)
        guard c.count > 1 else { return }
        var cu: [Double] = [0]
        for i in 1..<c.count { cu.append(cu[i - 1] + MKMapPoint(c[i - 1]).distance(to: MKMapPoint(c[i]))) }
        let total = cu.last ?? 0
        let k = r.distance > 0 ? total / r.distance : 1
        var liste: [EtapeGuidage] = []
        var faite: Double = 0
        var avant: [CLLocationCoordinate2D] = []
        for (i, st) in r.steps.enumerated() {
            let pc = points(st.polyline)
            var angle: Double?
            if let a = aDistance(avant, -20), let b = avant.last, let s0 = pc.first, let s1 = aDistance(pc, 20) {
                var d = capVers(s0, s1) - capVers(a, b)
                while d > 180 { d -= 360 }
                while d < -180 { d += 360 }
                angle = d
            }
            liste.append(analyser(st.instructions, angle: angle, premier: i == 0, dernier: i == r.steps.count - 1, debut: faite * k))
            faite += st.distance
            if pc.count >= 2 { avant = pc }
        }
        if liste.last?.genre != "arrivee" {
            liste.append(EtapeGuidage(texte: "Vous arrivez à destination", debut: total, genre: "arrivee", cote: 0, rue: ""))
        }
        if liste.count < 2 {
            liste.insert(EtapeGuidage(texte: "", debut: 0, genre: "depart", cote: 0, rue: ""), at: 0)
        }
        coords = c
        cum = cu
        long = total
        duree = r.expectedTravelTime
        etapes = liste
        annonce = [:]
        hors = 0
        etapeAff = -1
        // tracé : halo, bordure, trait, partie faite
        carte.ligne(id: "g-halo", points: c, couleur: PanneauGuidage.bleu, largeur: 19, opacite: 0.28)
        carte.ligne(id: "g-bord", points: c, couleur: UIColor(red: 0.09, green: 0.247, blue: 0.62, alpha: 1), largeur: 10.5, opacite: 1)
        carte.ligne(id: "g-trajet", points: c, couleur: PanneauGuidage.bleu, largeur: 7, opacite: 1)
        carte.ligne(id: "g-fait", points: c, couleur: UIColor(red: 0.635, green: 0.78, blue: 0.976, alpha: 1), largeur: 10.5, opacite: 1)  // déjà parcouru : bleu clair
        carte.avancer(id: "g-fait", fin: 0)
        if premier { premier = false } else if voixOn { voix.dire("Itinéraire recalculé") }
        if o.simulation {
            simCoords = c
            simD = 0
        }
        if let l = derniere { traiter(l) }
    }

    /// Consigne d'Apple → type de manœuvre (pour l'icône et les annonces), côté, nom de la rue.
    private func analyser(_ brut: String, angle: Double?, premier: Bool, dernier: Bool, debut: Double) -> EtapeGuidage {
        var t = brut.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix(".") { t.removeLast() }
        let bas = t.lowercased()
        var genre = "droit"
        var cote = 0
        if premier {
            genre = "depart"
        } else if dernier && bas.contains("destination") {
            genre = "arrivee"
            cote = bas.contains("droite") ? 1 : bas.contains("gauche") ? -1 : 0
        } else if bas.contains("rond-point") || bas.contains("giratoire") {
            genre = "rondpoint"
        } else if bas.contains("demi-tour") {
            genre = "demitour"
        } else if bas.contains("sortie") || bas.contains("bretelle") {
            genre = "sortie"
            cote = bas.contains("gauche") ? -1 : bas.contains("droite") ? 1 : ((angle ?? 0) < 0 ? -1 : 1)
        } else if let a = angle {
            let b = abs(a)
            cote = a > 0 ? 1 : -1
            genre = b < 25 ? "droit" : b < 50 ? "leger" : b < 130 ? "tourne" : b < 170 ? "franc" : "demitour"
            if bas.contains("à gauche") { cote = -1 } else if bas.contains("à droite") { cote = 1 }
            if genre == "droit" && (bas.contains("tournez") || bas.contains("prenez à")) { genre = "tourne" }
        } else if bas.contains("tournez") {
            genre = "tourne"
            cote = bas.contains("gauche") ? -1 : 1
        }
        var nom = ""
        if let re = try? NSRegularExpression(pattern: "\\s(?:sur|dans|par)\\s+(?:la |le |les |l['’])?([^,]+)$", options: [.caseInsensitive]),
           let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let rg = Range(m.range(at: 1), in: t) {
            nom = String(t[rg])
        }
        return EtapeGuidage(texte: t, debut: debut, genre: genre, cote: cote, rue: nom)
    }

    private func symbole(_ e: EtapeGuidage) -> UIImage? {
        let g = e.cote < 0
        let n: String
        switch e.genre {
        case "arrivee": n = "mappin.and.ellipse"
        case "rondpoint": n = "arrow.triangle.turn.up.right.circle"
        case "demitour": n = g ? "arrow.uturn.left" : "arrow.uturn.right"
        case "tourne", "franc": n = g ? "arrow.turn.up.left" : "arrow.turn.up.right"
        case "leger", "sortie": n = g ? "arrow.up.left" : "arrow.up.right"
        default: n = "arrow.up"
        }
        return UIImage(systemName: n)
    }

    // MARK: Simulation

    private func lancerSimulation(depuis c: CLLocationCoordinate2D) {
        guard simDepart == nil, !arrete else { return }
        simDepart = c
        gps.stopUpdatingLocation()
        let depart = CLLocation(latitude: c.latitude, longitude: c.longitude)
        traiter(depart)
        minuterie = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.pasSimulation() }
    }

    private func pasSimulation() {
        guard !arrete, !fini else { minuterie?.invalidate(); return }
        guard simCoords.count > 1, cum.count == simCoords.count else {
            if let d = simDepart { traiter(CLLocation(latitude: d.latitude, longitude: d.longitude)) }
            return
        }
        // plus lent à l'approche d'une manœuvre
        var v = 13.9
        if etapeAff > 0, etapeAff < etapes.count, etapes[etapeAff].debut - simD < 60 { v = 7 }
        simD = min(long, simD + v)
        let a = pointA(max(0, simD - 5)), b = pointA(simD)
        let cap = (capVers(a, b) + 360).truncatingRemainder(dividingBy: 360)
        let l = CLLocation(coordinate: b, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: cap, speed: v, timestamp: Date())
        traiter(l)
    }

    /// Point du tracé à une distance donnée depuis le départ.
    private func pointA(_ d: Double) -> CLLocationCoordinate2D {
        for j in 1..<cum.count where cum[j] >= d {
            let t = (d - cum[j - 1]) / max(0.001, cum[j] - cum[j - 1])
            let a = coords[j - 1], b = coords[j]
            return CLLocationCoordinate2D(latitude: a.latitude + t * (b.latitude - a.latitude), longitude: a.longitude + t * (b.longitude - a.longitude))
        }
        return coords.last ?? o.dest
    }

    // MARK: Calculs

    private func capVers(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let x = (b.longitude - a.longitude) * cos(a.latitude * .pi / 180), y = b.latitude - a.latitude
        return atan2(x, y) * 180 / .pi
    }

    private func aDistance(_ c: [CLLocationCoordinate2D], _ m: Double) -> CLLocationCoordinate2D? {
        guard c.count >= 2 else { return nil }
        let l = m >= 0 ? c : Array(c.reversed())
        var reste = abs(m)
        for i in 1..<l.count {
            let d = MKMapPoint(l[i - 1]).distance(to: MKMapPoint(l[i]))
            if d >= reste { return l[i] }
            reste -= d
        }
        return l.last
    }

    /// Point du tracé le plus proche : écart, distance parcourue, cap de la route, indice du segment.
    private func projeter(_ p: CLLocationCoordinate2D) -> (d: Double, al: Double, cap: Double, i: Int, pt: CLLocationCoordinate2D) {
        let kx = cos(p.latitude * .pi / 180) * 111320, ky = 110540.0
        let px = p.longitude * kx, py = p.latitude * ky
        var meilleur = Double.greatestFiniteMagnitude
        var r: (d: Double, al: Double, cap: Double, i: Int, pt: CLLocationCoordinate2D) = (0, 0, 0, 0, coords[0])
        for i in 0..<(coords.count - 1) {
            let ax = coords[i].longitude * kx, ay = coords[i].latitude * ky
            let dx = coords[i + 1].longitude * kx - ax, dy = coords[i + 1].latitude * ky - ay
            let L = dx * dx + dy * dy
            let t = L > 0 ? max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / L)) : 0
            let qx = ax + t * dx - px, qy = ay + t * dy - py
            let d = qx * qx + qy * qy
            if d < meilleur {
                meilleur = d
                let pt = CLLocationCoordinate2D(latitude: coords[i].latitude + t * (coords[i + 1].latitude - coords[i].latitude),
                                                longitude: coords[i].longitude + t * (coords[i + 1].longitude - coords[i].longitude))
                r = (0, cum[i] + t * (cum[i + 1] - cum[i]), atan2(dx, dy) * 180 / .pi, i, pt)
            }
        }
        r.d = sqrt(meilleur)
        return r
    }

    private func restant(depuis al: Double? = nil) -> (dist: Double, temps: Double) {
        guard long > 0 else { return (0, 0) }
        let a = al ?? (derniere.map { projeter($0.coordinate).al } ?? 0)
        let reste = max(0, long - a)
        return (reste, duree * reste / long)
    }

    // MARK: Affichage

    private func consigne(_ d: String, _ t: String, _ i: UIImage?) {
        panneau.dist.text = d
        panneau.consigne.text = t
        panneau.icone.image = i
        panneau.icone.isHidden = i == nil
    }

    private func texteDistance(_ m: Double) -> String {
        if m < 1000 { return "\(Int(m)) m" }
        let km = m / 1000
        if km >= 10 { return "\(Int(km.rounded())) km" }
        return String(format: "%.1f", km).replacingOccurrences(of: ".", with: ",") + " km"
    }

    private func texteDuree(_ s: Double) -> String {
        let mn = Int((s / 60).rounded())
        if mn < 60 { return "\(max(1, mn)) min" }
        return "\(mn / 60) h " + String(format: "%02d", mn % 60)
    }

    private func heure(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_BE")
        f.dateFormat = "H' h 'mm"
        return f.string(from: d)
    }
}
