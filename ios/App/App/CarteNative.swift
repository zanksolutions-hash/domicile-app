// Carte native de Domicile : la vraie carte Apple (MapKit) posée sous la vue web, avec la vue inclinée en 3D pendant le guidage.
// La partie web pilote la caméra, le tracé et les repères par le module CarteNative.
// Aucun nom ne passe par ici : seulement des coordonnées, des numéros de visite et des couleurs.
import UIKit
import MapKit
import WebKit
import Capacitor

// MARK: - Vue web qui laisse passer les gestes vers la carte

/// La vue web est transparente au-dessus de la carte. Un toucher hors des panneaux de l'interface
/// (zones envoyées par la partie web) va à la carte.
class WebCarte: WKWebView {
    weak var carte: CarteNativeVue?
    /// panneaux natifs du guidage, posés au-dessus de tout
    weak var panneau: UIView?
    var zones: [CGRect] = []

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        isOpaque = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isOpaque = false
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let p = panneau, !p.isHidden {
            let q = convert(point, to: p)
            if p.point(inside: q, with: event), let v = p.hitTest(q, with: event) { return v }
        }
        if let c = carte, !c.isHidden, !zones.contains(where: { $0.contains(point) }) {
            if let v = c.hitTest(convert(point, to: c), with: event) { return v }
        }
        return super.hitTest(point, with: event)
    }
}

// MARK: - Repère (patient, domicile, position, flèche de manœuvre)

final class Repere: NSObject, MKAnnotation {
    let id: String
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var genre: String
    var texte: String
    var rotation: Double = 0
    var visible = true
    var cliquable = false

    init(id: String, coordinate: CLLocationCoordinate2D, genre: String, texte: String) {
        self.id = id
        self.coordinate = coordinate
        self.genre = genre
        self.texte = texte
    }
}

/// Ligne du tracé (itinéraire, partie faite, manœuvre), dessinée dans l'ordre d'ajout.
final class Ligne {
    let id: String
    var points: [CLLocationCoordinate2D] = []
    var couleur = UIColor.systemBlue
    var largeur: CGFloat = 6
    var opacite: CGFloat = 1
    var fin: CGFloat = 1
    var poly: MKPolyline?
    init(id: String) { self.id = id }
}

// MARK: - Carte

final class CarteNativeVue: MKMapView, MKMapViewDelegate, UIGestureRecognizerDelegate {
    weak var plugin: CarteNativePlugin?
    /// appelé à chaque vrai geste du doigt (le guidage natif coupe alors son suivi)
    var surGeste: (() -> Void)?
    /// touche d'un repère : le guidage natif le prend (bornes) avant la page web
    var surRepere: ((String) -> Bool)?
    private var lignes: [String: Ligne] = [:]
    private var ordre: [String] = []
    private var parPoly: [ObjectIdentifier: Ligne] = [:]
    private var reperes: [String: Repere] = [:]
    private var images: [String: UIImage] = [:]
    private var marges = UIEdgeInsets.zero
    // dernière caméra demandée (lue à la place de camera, qui peut être en pleine animation)
    private var cibleCap: Double = 0
    private var cibleInc: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        isHidden = true
        showsCompass = false
        showsScale = false
        showsBuildings = true
        isPitchEnabled = true
        isRotateEnabled = true
        showsUserLocation = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(doigt(_:)))
        pan.minimumNumberOfTouches = 1
        let gestes: [UIGestureRecognizer] = [pan,
            UIPinchGestureRecognizer(target: self, action: #selector(doigt(_:))),
            UIRotationGestureRecognizer(target: self, action: #selector(doigt(_:)))]
        for g in gestes {
            g.delegate = self
            g.cancelsTouchesInView = false
            g.delaysTouchesBegan = false
            addGestureRecognizer(g)
        }
        if #available(iOS 16.0, *) {
            let conf = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
            conf.showsTraffic = false
            preferredConfiguration = conf
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non utilisé") }

    // MARK: Cadre décalé selon les marges de l'interface

    /// Le centre de la caméra tombe au milieu de la vue : on agrandit et décale la vue
    /// pour que ce milieu soit celui de la zone libre entre les panneaux.
    private func poserCadre(_ m: UIEdgeInsets) {
        guard let sup = superview else { return }
        let b = sup.bounds
        let dy = m.top - m.bottom, dx = m.left - m.right
        let y = dy < 0 ? dy : 0, x = dx < 0 ? dx : 0
        frame = CGRect(x: x, y: y, width: b.width + abs(dx), height: b.height + abs(dy))
        // le logo Plans et les mentions restent dans la partie visible
        let bas = max(0, frame.maxY - b.maxY)
        // logo Plans et mentions tout en bas de l'écran, sous la barre du bas
        insetsLayoutMarginsFromSafeArea = false
        layoutMargins = UIEdgeInsets(top: max(0, -y), left: max(0, -x) + 16, bottom: bas + 6, right: 16)
        setNeedsLayout()
    }

    func recadrer() { poserCadre(marges) }

    /// Points d'intérêt (commerces, etc.) affichés ou masqués.
    func pointsInteret(_ on: Bool) {
        if #available(iOS 16.0, *), let conf = preferredConfiguration as? MKStandardMapConfiguration {
            conf.pointOfInterestFilter = on ? nil : .excludingAll
            preferredConfiguration = conf
        } else {
            pointOfInterestFilter = on ? nil : .excludingAll
        }
    }

    /// Zoom de la partie web (tuiles de 512 px) vers la distance de la caméra, pour la hauteur réelle de la vue.
    func distancePour(zoom: Double, lat: Double) -> Double {
        let mpp = 78271.517 * cos(lat * .pi / 180) / pow(2, zoom)
        return mpp * Double(bounds.height) * 1.2
    }

    func viser(centre: CLLocationCoordinate2D?, zoom: Double?, cap: Double?, inclinaison: Double?, marges m: UIEdgeInsets?, duree: Double) {
        if let m = m { marges = m }
        let c = centre ?? camera.centerCoordinate
        let poser = {
            self.poserCadre(self.marges)
            let d = zoom.map { self.distancePour(zoom: $0, lat: c.latitude) } ?? self.camera.centerCoordinateDistance
            if let i = inclinaison { self.cibleInc = i }
            if let h = cap { self.cibleCap = h }
            let cam = MKMapCamera(lookingAtCenter: c, fromDistance: d,
                                  pitch: CGFloat(self.cibleInc), heading: self.cibleCap)
            self.camera = cam
        }
        if duree > 0 {
            UIView.animate(withDuration: duree, delay: 0,
                           options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction], animations: poser)
        } else {
            poser()
        }
    }

    // MARK: Suivi de la position (caméra et flèche calculées ici, comme dans Plans)

    private var moi: Repere?
    private(set) var suivi = false
    private var suiviPlat = false
    private var suiviNord = false
    private var derniere: CLLocationCoordinate2D?
    private var dernierCap: Double = 0
    private var derniereVitesse: Double = 0
    private var distLisse: Double = 0

    /// Active ou coupe le suivi ; `fleche: false` retire la flèche de position.
    func suivre(actif: Bool, plat: Bool?, nord: Bool?, marges m: UIEdgeInsets?, fleche: Bool?) {
        if let p = plat { suiviPlat = p }
        if let n = nord { suiviNord = n }
        if let m = m { marges = m }
        if fleche == false, let r = moi { removeAnnotation(r); moi = nil; derniere = nil }
        suivi = actif
        if actif, let c = derniere {
            UIView.animate(withDuration: 0.6, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.poserCamera(c, cap: self.dernierCap, vitesse: self.derniereVitesse, lisser: false)
            }
        }
    }

    /// Nouvelle position : la flèche glisse jusqu'à elle pendant `duree` secondes, la caméra suit si le suivi est actif.
    func position(_ c: CLLocationCoordinate2D, cap: Double, vitesse: Double, duree: Double) {
        derniere = c
        dernierCap = cap
        derniereVitesse = vitesse
        let r: Repere
        if let x = moi { r = x } else {
            r = Repere(id: "moi", coordinate: c, genre: "fleche", texte: "")
            moi = r
            addAnnotation(r)
        }
        r.rotation = cap
        let bouger = {
            r.coordinate = c
            if self.suivi { self.poserCamera(c, cap: cap, vitesse: vitesse, lisser: duree > 0) }
        }
        if duree > 0 {
            UIView.animate(withDuration: duree, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction], animations: bouger)
        } else {
            bouger()
        }
        if let v = view(for: r) { tourner(v, r) }
    }

    /// Distance de la caméra selon la vitesse (lissée pour éviter les à-coups), vue inclinée ou à plat.
    private func poserCamera(_ c: CLLocationCoordinate2D, cap: Double, vitesse: Double, lisser: Bool) {
        poserCadre(marges)
        let base: Double = vitesse > 22 ? 1150 : vitesse > 12 ? 850 : 600
        let voulu = suiviPlat ? base * 1.5 : base
        distLisse = (lisser && distLisse > 0) ? distLisse * 0.85 + voulu * 0.15 : voulu
        cibleInc = suiviPlat ? 0 : 58
        cibleCap = suiviNord ? 0 : cap
        camera = MKMapCamera(lookingAtCenter: c, fromDistance: distLisse, pitch: CGFloat(cibleInc), heading: cibleCap)
    }

    func cadrer(_ pts: [CLLocationCoordinate2D], marges m: UIEdgeInsets, unSeul: Bool, duree: Double) {
        guard !pts.isEmpty else { return }
        suivi = false
        marges = .zero
        poserCadre(.zero)
        let plat = camera.copy() as! MKMapCamera
        plat.pitch = 0
        plat.heading = 0
        cibleInc = 0
        cibleCap = 0
        setCamera(plat, animated: false)
        var r = MKMapRect.null
        for p in pts { r = r.union(MKMapRect(origin: MKMapPoint(p), size: MKMapSize(width: 0, height: 0))) }
        let mini = MKMapPointsPerMeterAtLatitude(pts[0].latitude) * (unSeul ? 700 : 450)
        if r.size.width < mini { r = r.insetBy(dx: -(mini - r.size.width) / 2, dy: 0) }
        if r.size.height < mini { r = r.insetBy(dx: 0, dy: -(mini - r.size.height) / 2) }
        setVisibleMapRect(r, edgePadding: m, animated: duree > 0)
    }

    // MARK: Lignes

    func ligne(id: String, points: [CLLocationCoordinate2D]?, couleur: UIColor?, largeur: CGFloat?, opacite: CGFloat?) {
        let l: Ligne
        if let x = lignes[id] { l = x } else { l = Ligne(id: id); lignes[id] = l; ordre.append(id) }
        if let p = points { l.points = p }
        if let c = couleur { l.couleur = c }
        if let w = largeur { l.largeur = w }
        if let o = opacite { l.opacite = o }
        if let old = l.poly { removeOverlay(old); parPoly[ObjectIdentifier(old)] = nil; l.poly = nil }
        guard l.points.count >= 2 else { return }
        let poly = MKPolyline(coordinates: l.points, count: l.points.count)
        l.poly = poly
        parPoly[ObjectIdentifier(poly)] = l
        let avant = ordre.prefix(while: { $0 != id }).filter { lignes[$0]?.poly != nil }.count
        insertOverlay(poly, at: avant, level: .aboveRoads)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let poly = overlay as? MKPolyline, let l = parPoly[ObjectIdentifier(poly)] else {
            return MKOverlayRenderer(overlay: overlay)
        }
        let r = MKPolylineRenderer(polyline: poly)
        r.strokeColor = l.couleur.withAlphaComponent(l.opacite)
        r.lineWidth = l.largeur
        r.lineCap = .round
        r.lineJoin = .round
        r.strokeEnd = l.fin
        return r
    }

    // Avance une ligne sans la retirer de la carte (sinon le tracé clignote)
    func avancer(id: String, fin: CGFloat) {
        guard let l = lignes[id] else { return }
        let f = max(0, min(1, fin))
        if abs(f - l.fin) < 0.0003 { return }
        l.fin = f
        if let p = l.poly, let r = renderer(for: p) as? MKPolylineRenderer {
            r.strokeEnd = f
            r.setNeedsDisplay()
        }
    }

    // MARK: Repères

    func repere(id: String, coord: CLLocationCoordinate2D?, genre: String?, texte: String?, rotation: Double?, visible: Bool?, cliquable: Bool?) {
        if let r = reperes[id] {
            if let c = coord { r.coordinate = c }
            var refaire = false
            if let g = genre, g != r.genre { r.genre = g; refaire = true }
            if let t = texte, t != r.texte { r.texte = t; refaire = true }
            if let v = cliquable { r.cliquable = v }
            if let a = rotation { r.rotation = a }
            if let v = visible { r.visible = v }
            if refaire, let v = view(for: r) { habiller(v, r) } else if let v = view(for: r) { tourner(v, r); v.isHidden = !r.visible }
            return
        }
        guard let c = coord else { return }
        let r = Repere(id: id, coordinate: c, genre: genre ?? "num", texte: texte ?? "")
        r.rotation = rotation ?? 0
        r.visible = visible ?? true
        r.cliquable = cliquable ?? false
        reperes[id] = r
        addAnnotation(r)
    }

    func retirer(_ ids: [String]) {
        let l = ids.compactMap { reperes.removeValue(forKey: $0) }
        removeAnnotations(l)
    }

    func toutEffacer() {
        if let r = moi { removeAnnotation(r); moi = nil; derniere = nil }
        suivi = false
        removeAnnotations(Array(reperes.values))
        reperes.removeAll()
        removeOverlays(overlays)
        lignes.removeAll()
        ordre.removeAll()
        parPoly.removeAll()
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let r = annotation as? Repere else { return nil }
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: "repere") ?? MKAnnotationView(annotation: r, reuseIdentifier: "repere")
        v.annotation = r
        v.canShowCallout = false
        v.displayPriority = .required
        v.collisionMode = .none
        habiller(v, r)
        return v
    }

    private func habiller(_ v: MKAnnotationView, _ r: Repere) {
        v.image = image(r.genre, r.texte)
        v.centerOffset = r.genre == "pin" ? CGPoint(x: 0, y: -22) : .zero
        if #available(iOS 14.0, *) {
            v.zPriority = r.genre == "fleche" ? .max : r.genre == "pointe" ? MKAnnotationViewZPriority(rawValue: 900) : .defaultUnselected
        }
        v.isHidden = !r.visible
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = r.genre == "pointe" ? 0 : 0.3
        v.layer.shadowRadius = 3
        v.layer.shadowOffset = CGSize(width: 0, height: 2)
        tourner(v, r)
    }

    private func tourner(_ v: MKAnnotationView, _ r: Repere) {
        guard r.genre == "fleche" || r.genre == "pointe" else { v.transform = .identity; return }
        let a = (r.rotation - camera.heading) * .pi / 180
        v.transform = CGAffineTransform(rotationAngle: CGFloat(a))
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        for r in reperes.values where r.genre == "fleche" || r.genre == "pointe" {
            if let v = view(for: r) { tourner(v, r) }
        }
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let r = view.annotation as? Repere else { return }
        mapView.deselectAnnotation(r, animated: false)
        if let f = surRepere, f(r.id) { return }
        if r.cliquable { plugin?.notifyListeners("repere", data: ["id": r.id]) }
    }

    /// Seul un vrai geste du doigt sur la carte arrête le suivi de la position (jamais une animation de la caméra).
    private var signale = false
    @objc private func doigt(_ g: UIGestureRecognizer) {
        switch g.state {
        case .began: signale = false
        case .changed:
            guard !signale else { return }
            var vrai = false
            if let p = g as? UIPanGestureRecognizer { let t = p.translation(in: self); vrai = hypot(t.x, t.y) > 24 }
            else if let p = g as? UIPinchGestureRecognizer { vrai = abs(p.scale - 1) > 0.08 }
            else if let r = g as? UIRotationGestureRecognizer { vrai = abs(r.rotation) > 0.15 }
            if vrai { signale = true; suivi = false; surGeste?(); plugin?.notifyListeners("geste", data: [:]) }
        default: break
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }

    // MARK: Dessin des repères (mêmes formes que la version web)

    private func image(_ genre: String, _ texte: String) -> UIImage {
        let cle = genre + "|" + texte
        if let i = images[cle] { return i }
        let encre = UIColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1)
        let i: UIImage
        switch genre {
        case "pin":
            i = UIGraphicsImageRenderer(size: CGSize(width: 34, height: 44)).image { _ in
                let s = 34.0 / 32.0
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 16 * s, y: 41 * s))
                p.addCurve(to: CGPoint(x: 2 * s, y: 15.5 * s), controlPoint1: CGPoint(x: 16 * s, y: 41 * s), controlPoint2: CGPoint(x: 2 * s, y: 27 * s))
                p.addArc(withCenter: CGPoint(x: 16 * s, y: 15.5 * s), radius: 14 * s, startAngle: .pi, endAngle: 0, clockwise: true)
                p.addCurve(to: CGPoint(x: 16 * s, y: 41 * s), controlPoint1: CGPoint(x: 30 * s, y: 27 * s), controlPoint2: CGPoint(x: 16 * s, y: 41 * s))
                p.close()
                UIColor(red: 0.898, green: 0.282, blue: 0.302, alpha: 1).setFill()
                p.fill()
                UIColor.white.setStroke()
                p.lineWidth = 2
                p.stroke()
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: (16 - 5.5) * s, y: (15.5 - 5.5) * s, width: 11 * s, height: 11 * s)).fill()
            }
        case "fleche":
            i = pointeurDomicile()
        case "pointe":
            i = UIGraphicsImageRenderer(size: CGSize(width: 34, height: 34)).image { _ in
                let s = 34.0 / 24.0
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 12 * s, y: 3 * s))
                p.addLine(to: CGPoint(x: 21 * s, y: 19 * s))
                p.addLine(to: CGPoint(x: 3 * s, y: 19 * s))
                p.close()
                UIColor.white.setFill()
                p.fill()
                UIColor(red: 0.051, green: 0.165, blue: 0.42, alpha: 1).setStroke()
                p.lineWidth = 2 * s
                p.lineJoinStyle = .round
                p.stroke()
            }
        case "depart":
            i = UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18)).image { _ in
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 18, height: 18)).fill()
                UIColor(red: 0.11, green: 0.494, blue: 0.839, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 3, y: 3, width: 12, height: 12)).fill()
            }
        case "borne":
            i = UIGraphicsImageRenderer(size: CGSize(width: 34, height: 34)).image { _ in
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 34, height: 34)).fill()
                UIColor(red: 0.184, green: 0.62, blue: 0.267, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: 30, height: 30)).fill()
                let conf = UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
                if let h = UIImage(systemName: "bolt.fill", withConfiguration: conf)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                    h.draw(in: CGRect(x: 17 - h.size.width / 2, y: 17 - h.size.height / 2, width: h.size.width, height: h.size.height))
                }
            }
        case "maison":
            i = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { _ in
                let p = UIBezierPath(roundedRect: CGRect(x: 1, y: 1, width: 30, height: 30), cornerRadius: 9)
                UIColor.white.setFill()
                p.fill()
                encre.setStroke()
                p.lineWidth = 2
                p.stroke()
                let conf = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
                if let h = UIImage(systemName: "house", withConfiguration: conf)?.withTintColor(encre, renderingMode: .alwaysOriginal) {
                    h.draw(in: CGRect(x: 16 - h.size.width / 2, y: 16 - h.size.height / 2, width: h.size.width, height: h.size.height))
                }
            }
        default:
            // numéro de visite : suivant (vert, plus grand), urgent (rouge), fait (gris), autre (noir)
            let grand = genre == "suivant" || genre == "suivant-urgent"
            let d: CGFloat = grand ? 38 : 32
            let fond: UIColor = genre.hasSuffix("urgent") ? UIColor(red: 0.898, green: 0.282, blue: 0.302, alpha: 1)
                : genre == "suivant" ? UIColor(red: 0.184, green: 0.62, blue: 0.267, alpha: 1)
                : genre == "fait" ? UIColor(red: 0.604, green: 0.604, blue: 0.588, alpha: 1) : encre
            i = UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { _ in
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: d, height: d)).fill()
                fond.setFill()
                UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: d - 4, height: d - 4)).fill()
                let t = NSAttributedString(string: texte, attributes: [
                    .font: UIFont.systemFont(ofSize: grand ? 16 : 14, weight: .semibold),
                    .foregroundColor: UIColor.white])
                let z = t.size()
                t.draw(at: CGPoint(x: (d - z.width) / 2, y: (d - z.height) / 2))
            }
        }
        images[cle] = i
        return i
    }
}

// MARK: - Module appelé depuis la partie web

/// Nombre venu de la partie web, quel que soit son type côté Swift.
func nombre(_ a: Any?) -> Double? {
    if let n = a as? NSNumber { return n.doubleValue }
    if let d = a as? Double { return d }
    if let i = a as? Int { return Double(i) }
    return nil
}

@objc(CarteNativePlugin)
public class CarteNativePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "CarteNativePlugin"
    public let jsName = "CarteNative"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "afficher", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "camera", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cadrer", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ligne", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "repere", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "retirer", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "effacer", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "zones", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "style", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "suivre", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "position", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "itineraire", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "guider", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "finGuidage", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "bornes", returnType: CAPPluginReturnPromise)
    ]
    private var guidage: Guidage?

    private var vue: CarteNativeVue?
    private var fondWeb: UIColor?

    /// La carte est créée au premier usage et glissée sous le contenu de la vue web.
    private func carte() -> CarteNativeVue? {
        if let v = vue { return v }
        guard let web = bridge?.webView else { return nil }
        let v = CarteNativeVue(frame: web.bounds)
        v.plugin = self
        web.insertSubview(v, at: 0)
        (web as? WebCarte)?.carte = v
        vue = v
        return v
    }

    private static func coord(_ a: Any?) -> CLLocationCoordinate2D? {
        guard let p = a as? [Any], p.count >= 2, let lon = nombre(p[0]), let lat = nombre(p[1]) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private static func marges(_ o: JSObject?) -> UIEdgeInsets? {
        guard let o = o else { return nil }
        func n(_ k: String) -> CGFloat { CGFloat(nombre(o[k]) ?? 0) }
        return UIEdgeInsets(top: n("top"), left: n("left"), bottom: n("bottom"), right: n("right"))
    }

    private static func couleur(_ s: String?) -> UIColor? {
        guard var h = s?.trimmingCharacters(in: .whitespaces), h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    private func num(_ call: CAPPluginCall, _ k: String) -> Double? {
        nombre(call.options[k])
    }

    @objc func afficher(_ call: CAPPluginCall) {
        let on = call.getBool("visible") ?? false
        DispatchQueue.main.async {
            guard let web = self.bridge?.webView, let v = self.carte() else { return call.resolve() }
            if self.fondWeb == nil { self.fondWeb = web.backgroundColor }
            if on {
                v.frame = web.bounds
                v.recadrer()
                web.backgroundColor = .clear
                web.scrollView.backgroundColor = .clear
                v.isHidden = false
            } else {
                v.isHidden = true
                (web as? WebCarte)?.zones = []
                web.backgroundColor = self.fondWeb
                web.scrollView.backgroundColor = self.fondWeb
            }
            call.resolve()
        }
    }

    @objc func style(_ call: CAPPluginCall) {
        let sombre = call.getBool("sombre") ?? false
        let poi = call.getBool("poi")
        DispatchQueue.main.async {
            guard let v = self.carte() else { return call.resolve() }
            v.overrideUserInterfaceStyle = sombre ? .dark : .light
            if let poi = poi {
                if #available(iOS 16.0, *), let conf = v.preferredConfiguration as? MKStandardMapConfiguration {
                    conf.pointOfInterestFilter = poi ? nil : .excludingAll
                    v.preferredConfiguration = conf
                } else {
                    v.pointOfInterestFilter = poi ? nil : .excludingAll
                }
            }
            call.resolve()
        }
    }

    @objc func camera(_ call: CAPPluginCall) {
        let c = Self.coord(call.options["centre"])
        let z = num(call, "zoom"), cap = num(call, "cap"), inc = num(call, "inclinaison")
        let m = Self.marges(call.getObject("marges"))
        let d = num(call, "duree") ?? 0
        DispatchQueue.main.async {
            guard let v = self.carte() else { return call.resolve() }
            v.viser(centre: c, zoom: z, cap: cap, inclinaison: inc, marges: m, duree: d / 1000)
            // relevé de contrôle : caméra réellement posée par MapKit
            call.resolve(["inc": Double(v.camera.pitch), "cap": v.camera.heading,
                          "dist": v.camera.centerCoordinateDistance, "alt": v.camera.altitude])
        }
    }

    @objc func suivre(_ call: CAPPluginCall) {
        let actif = call.getBool("actif") ?? false
        let plat = call.getBool("plat"), nord = call.getBool("nord"), fleche = call.getBool("fleche")
        let m = Self.marges(call.getObject("marges"))
        DispatchQueue.main.async {
            self.carte()?.suivre(actif: actif, plat: plat, nord: nord, marges: m, fleche: fleche)
            call.resolve()
        }
    }

    @objc func position(_ call: CAPPluginCall) {
        guard let c = Self.coord(call.options["coord"]) else { return call.reject("coord manquante") }
        let cap = num(call, "cap") ?? 0, v = num(call, "vitesse") ?? 0, d = num(call, "duree") ?? 0
        DispatchQueue.main.async {
            self.carte()?.position(c, cap: cap, vitesse: v, duree: d / 1000)
            call.resolve()
        }
    }

    /// Itinéraire en voiture calculé par Apple (MKDirections) : tracé, consignes en français et angle de chaque virage.
    /// Seules des coordonnées partent vers Apple, jamais un nom de patient.
    @objc func itineraire(_ call: CAPPluginCall) {
        guard let de = Self.coord(call.options["de"]), let vers = Self.coord(call.options["vers"]) else { return call.reject("points manquants") }
        let sansAutoroute = call.getBool("sansAutoroute") ?? false
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: de))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: vers))
        req.transportType = .automobile
        req.requestsAlternateRoutes = false
        if #available(iOS 16.0, *), sansAutoroute { req.highwayPreference = .avoid }
        DispatchQueue.main.async {
            MKDirections(request: req).calculate { rep, err in
                guard let r = rep?.routes.first else { return call.reject(err?.localizedDescription ?? "aucun itinéraire") }
                func pts(_ p: MKPolyline) -> [CLLocationCoordinate2D] {
                    var c = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: p.pointCount)
                    p.getCoordinates(&c, range: NSRange(location: 0, length: p.pointCount))
                    return c
                }
                func cap(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
                    let x = (b.longitude - a.longitude) * cos(a.latitude * .pi / 180), y = b.latitude - a.latitude
                    return atan2(x, y) * 180 / .pi
                }
                /// point situé à `m` mètres du début (m > 0) ou de la fin (m < 0) d'une suite de points
                func aDist(_ c: [CLLocationCoordinate2D], _ m: Double) -> CLLocationCoordinate2D? {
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
                var etapes: [[String: Any]] = []
                var avant: [CLLocationCoordinate2D] = []
                for st in r.steps {
                    let c = pts(st.polyline)
                    var e: [String: Any] = ["distance": st.distance, "txt": st.instructions]
                    // angle du virage au début de l'étape : cap en sortie moins cap en entrée (positif = à droite)
                    if let a = aDist(avant, -20), let b = avant.last, let s0 = c.first, let s1 = aDist(c, 20) {
                        var d = cap(s0, s1) - cap(a, b)
                        while d > 180 { d -= 360 }
                        while d < -180 { d += 360 }
                        e["angle"] = d
                    }
                    etapes.append(e)
                    if c.count >= 2 { avant = c }
                }
                let tout = pts(r.polyline).map { [$0.longitude, $0.latitude] }
                call.resolve(["coords": tout, "distance": r.distance, "duree": r.expectedTravelTime, "etapes": etapes])
            }
        }
    }

    /// Guidage entièrement natif vers une destination (la page reçoit ensuite l'évènement « guidage »).
    @objc func guider(_ call: CAPPluginCall) {
        guard let d = Self.coord(call.options["vers"]) else { return call.reject("destination manquante") }
        var o = OptionsGuidage()
        o.dest = d
        o.id = call.getString("id") ?? ""
        o.titre = call.getString("titre") ?? ""
        o.nom = call.getString("nom") ?? ""
        o.adresse = call.getString("adresse") ?? ""
        o.tel = call.getString("tel") ?? ""
        o.qui = call.getString("qui") ?? ""
        o.fem = call.getBool("fem") ?? false
        o.suivant = call.getBool("suivant") ?? false
        o.peutFaire = call.getBool("peutFaire") ?? false
        o.plat = (call.getString("vue") ?? "relief") == "plat"
        o.nord = call.getBool("nord") ?? false
        o.voix = call.getString("voix") ?? "tout"
        o.vitesse = call.getBool("vitesse") ?? true
        o.sansAutoroute = call.getBool("sansAutoroute") ?? false
        o.simulation = call.getBool("simulation") ?? false
        o.borne = call.getBool("borne") ?? false
        o.apres = num(call, "apres") ?? 0
        DispatchQueue.main.async {
            guard let web = self.bridge?.webView, let v = self.carte() else { return call.reject("carte absente") }
            self.guidage?.arreter(etat: nil)
            let g = Guidage(plugin: self, carte: v, hote: web, options: o)
            self.guidage = g
            g.demarrer()
            call.resolve()
        }
    }

    /// Bornes de recharge connues d'Apple autour de points donnés (seules des coordonnées partent vers Apple).
    static func chercherBornes(autour pts: [CLLocationCoordinate2D], rayon: Double, fin: @escaping ([MKMapItem]) -> Void) {
        var vus = Set<String>(), tout: [MKMapItem] = [], reste = pts.count
        if reste == 0 { return fin([]) }
        for c in pts {
            let r = MKLocalPointsOfInterestRequest(center: c, radius: rayon)
            r.pointOfInterestFilter = MKPointOfInterestFilter(including: [.evCharger])
            MKLocalSearch(request: r).start { rep, _ in
                DispatchQueue.main.async {
                    for it in rep?.mapItems ?? [] {
                        let k = String(format: "%.4f,%.4f", it.placemark.coordinate.latitude, it.placemark.coordinate.longitude)
                        if vus.insert(k).inserted { tout.append(it) }
                    }
                    reste -= 1
                    if reste == 0 { fin(tout) }
                }
            }
        }
    }

    @objc func bornes(_ call: CAPPluginCall) {
        let pts = ((call.options["autour"] as? [Any]) ?? []).compactMap { Self.coord($0) }
        let rayon = num(call, "rayon") ?? 4000
        DispatchQueue.main.async {
            Self.chercherBornes(autour: pts, rayon: rayon) { l in
                call.resolve(["bornes": l.map { it -> [String: Any] in
                    ["nom": it.name ?? "Borne de recharge", "lat": it.placemark.coordinate.latitude,
                     "lon": it.placemark.coordinate.longitude, "adresse": it.placemark.title ?? ""]
                }])
            }
        }
    }

    @objc func finGuidage(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            self.guidage?.arreter(etat: nil)
            self.guidage = nil
            call.resolve()
        }
    }

    @objc func cadrer(_ call: CAPPluginCall) {
        let pts = (call.options["points"] as? [Any] ?? []).compactMap { Self.coord($0) }
        let m = Self.marges(call.getObject("marges")) ?? .zero
        let un = call.getBool("unSeul") ?? false
        let d = num(call, "duree") ?? 0
        DispatchQueue.main.async {
            self.carte()?.cadrer(pts, marges: m, unSeul: un, duree: d)
            call.resolve()
        }
    }

    @objc func ligne(_ call: CAPPluginCall) {
        guard let id = call.getString("id") else { return call.reject("id manquant") }
        let pts = (call.options["points"] as? [Any])?.compactMap { Self.coord($0) }
        let c = Self.couleur(call.getString("couleur"))
        let w = num(call, "largeur").map { CGFloat($0) }
        let o = num(call, "opacite").map { CGFloat($0) }
        DispatchQueue.main.async {
            self.carte()?.ligne(id: id, points: pts, couleur: c, largeur: w, opacite: o)
            call.resolve()
        }
    }

    @objc func repere(_ call: CAPPluginCall) {
        guard let id = call.getString("id") else { return call.reject("id manquant") }
        let c = Self.coord(call.options["coord"])
        let g = call.getString("genre"), t = call.getString("texte")
        let r = num(call, "rotation")
        let vis = call.getBool("visible"), cl = call.getBool("cliquable")
        DispatchQueue.main.async {
            self.carte()?.repere(id: id, coord: c, genre: g, texte: t, rotation: r, visible: vis, cliquable: cl)
            call.resolve()
        }
    }

    @objc func retirer(_ call: CAPPluginCall) {
        let ids = call.getArray("ids", String.self) ?? []
        DispatchQueue.main.async {
            self.carte()?.retirer(ids)
            call.resolve()
        }
    }

    @objc func effacer(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            self.carte()?.toutEffacer()
            call.resolve()
        }
    }

    /// Rectangles (en points) des panneaux posés sur la carte : un toucher dedans reste à la vue web.
    @objc func zones(_ call: CAPPluginCall) {
        let l = (call.options["rects"] as? [Any] ?? []).compactMap { a -> CGRect? in
            guard let r = a as? [Any], r.count == 4 else { return nil }
            let n = r.map { CGFloat(nombre($0) ?? 0) }
            return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }
        DispatchQueue.main.async {
            (self.bridge?.webView as? WebCarte)?.zones = l
            call.resolve()
        }
    }
}


/// Pointeur de position de Domicile, le même sur le téléphone et sur CarPlay :
/// flèche noire bordée de blanc (lisible de jour comme de nuit) sur un halo vert.
func pointeurDomicile() -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { _ in
        UIColor(red: 0.184, green: 0.62, blue: 0.357, alpha: 0.24).setFill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 64, height: 64)).fill()
        let s = 44.0 / 24.0, o = 10.0
        let p = UIBezierPath()
        p.move(to: CGPoint(x: o + 12 * s, y: o + 3.5 * s))
        p.addLine(to: CGPoint(x: o + 18.5 * s, y: o + 19.5 * s))
        p.addLine(to: CGPoint(x: o + 12 * s, y: o + 15.7 * s))
        p.addLine(to: CGPoint(x: o + 5.5 * s, y: o + 19.5 * s))
        p.close()
        UIColor.white.setStroke()
        p.lineWidth = 2.4 * s
        p.lineJoinStyle = .round
        p.stroke()
        UIColor(red: 0.102, green: 0.102, blue: 0.102, alpha: 1).setFill()
        p.fill()
    }
}
