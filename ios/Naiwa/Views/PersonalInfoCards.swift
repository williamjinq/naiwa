import SwiftUI

// MARK: - Countries

/// Countries are stored as ISO 3166-1 alpha-2 codes ("CN", "US"); shown in the user's language.
enum Country {
    static let codes: [String] = Locale.Region.isoRegions
        .map(\.identifier)
        .filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }

    static func name(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }

    static func englishName(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
    }

    static func isCode(_ raw: String?) -> Bool {
        guard let raw, raw.count == 2 else { return false }
        return raw.allSatisfy { $0.isASCII && $0.isUppercase }
    }

    /// A stored value for display: codes become names, free text stays as typed.
    static func display(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return isCode(raw) ? name(raw) : raw
    }

    static func flag(_ code: String) -> String {
        code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }.map { String($0) }.joined()
    }

    /// ICAO 9303 three-letter codes for the MRZ (Germany is the odd one: "D").
    static func alpha3(_ code: String) -> String {
        let map: [String: String] = [
            "CN": "CHN", "HK": "CHN", "MO": "CHN", "TW": "TWN", "US": "USA", "GB": "GBR", "JP": "JPN", "KR": "KOR",
            "SG": "SGP", "MY": "MYS", "TH": "THA", "VN": "VNM", "PH": "PHL", "ID": "IDN", "IN": "IND", "AU": "AUS",
            "NZ": "NZL", "CA": "CAN", "MX": "MEX", "BR": "BRA", "AR": "ARG", "FR": "FRA", "DE": "D", "IT": "ITA",
            "ES": "ESP", "NL": "NLD", "BE": "BEL", "CH": "CHE", "AT": "AUT", "SE": "SWE", "NO": "NOR", "DK": "DNK",
            "FI": "FIN", "IE": "IRL", "PT": "PRT", "PL": "POL", "CZ": "CZE", "GR": "GRC", "RU": "RUS", "UA": "UKR",
            "TR": "TUR", "AE": "ARE", "SA": "SAU", "QA": "QAT", "IL": "ISR", "EG": "EGY", "ZA": "ZAF", "NG": "NGA",
            "KE": "KEN", "PK": "PAK", "BD": "BGD", "LK": "LKA", "NP": "NPL", "KH": "KHM", "MM": "MMR", "LA": "LAO",
            "MN": "MNG", "KZ": "KAZ", "CL": "CHL", "CO": "COL", "PE": "PER",
        ]
        return map[code.uppercased()] ?? code.uppercased()
    }

    /// Passport cover colors: roughly the real ones, deep tones that take gold foil.
    static func passportCover(_ code: String?) -> (Color, Color) {
        let burgundy = (Color(hex: 0x6E1A2A), Color(hex: 0x4A0F1C))
        let red = (Color(hex: 0x8A1E26), Color(hex: 0x5C1218))
        let navy = (Color(hex: 0x1E2B4A), Color(hex: 0x111A30))
        let blueBlack = (Color(hex: 0x1A2030), Color(hex: 0x0D111B))
        let green = (Color(hex: 0x1F4A3A), Color(hex: 0x123025))
        let eu: Set<String> = ["FR", "DE", "IT", "ES", "NL", "BE", "AT", "SE", "DK", "FI", "IE", "PT", "PL", "CZ", "GR"]
        switch code?.uppercased() {
        case "CN", "SG", "JP", "MO": return red
        case "US", "CA", "AU", "NZ", "IN", "KR", "BR", "AR", "CL": return navy
        case "GB", "CH", "NO": return blueBlack
        case "SA", "AE", "PK", "BD", "MX", "NG", "QA": return green
        case "HK": return navy
        case let c? where eu.contains(c): return burgundy
        default: return navy
        }
    }
}

// MARK: - MRZ

/// The machine-readable zone of a passport data page (ICAO 9303 TD3: two lines of 44).
enum MRZ {
    static func passport(_ f: [String: String]) -> [String]? {
        guard let surname = f["surname"], !surname.isEmpty, let number = f["number"], !number.isEmpty else { return nil }
        let issuing = Country.alpha3(f["issuingCountry"] ?? f["nationality"] ?? "")
        let nationality = Country.alpha3(f["nationality"] ?? f["issuingCountry"] ?? "")
        let names = clean(surname) + "<<" + clean(f["givenNames"] ?? "").replacingOccurrences(of: " ", with: "<")
        let line1 = pad("P<" + pad(issuing, 3) + names, 44)

        let num = pad(clean(number), 9)
        let dob = yymmdd(f["dateOfBirth"])
        let exp = yymmdd(f["expiryDate"])
        let sex = ["M", "F"].contains(f["sex"]?.uppercased() ?? "") ? f["sex"]!.uppercased() : "<"
        let personal = String(repeating: "<", count: 14)
        let numCD = check(num), dobCD = check(dob), expCD = check(exp), personalCD = check(personal)
        let composite = check(num + numCD + dob + dobCD + exp + expCD + personal + personalCD)
        let line2 = num + numCD + pad(nationality, 3) + dob + dobCD + sex + exp + expCD + personal + personalCD + composite
        return [line1, String(line2.prefix(44))]
    }

    private static func clean(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .init(identifier: "en_US")).uppercased()
        return String(folded.map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? $0 : "<" })
    }

    private static func pad(_ s: String, _ n: Int) -> String {
        s.count >= n ? String(s.prefix(n)) : s + String(repeating: "<", count: n - s.count)
    }

    private static func yymmdd(_ date: String?) -> String {
        guard let d = date, d.count >= 10 else { return "<<<<<<" }
        let p = d.split(separator: "-")
        guard p.count == 3 else { return "<<<<<<" }
        return "\(p[0].suffix(2))\(p[1])\(p[2].prefix(2))"
    }

    private static func check(_ s: String) -> String {
        let weights = [7, 3, 1]
        var sum = 0
        for (i, ch) in s.enumerated() {
            let v: Int
            if let n = ch.wholeNumberValue { v = n }
            else if ch.isLetter, let a = ch.asciiValue { v = Int(a) - 55 }
            else { v = 0 }
            sum += v * weights[i % 3]
        }
        return String(sum % 10)
    }
}

// MARK: - Document card

/// One entry drawn as the real thing: passport cover, ID card, licence, loyalty card, envelope, business card.
struct DocumentCard: View {
    let item: PersonalInfoItem
    var revealNumber = false

    static let height: CGFloat = 212

    private var f: [String: String] { item.fields }

    private var maskedNumber: String? {
        guard let n = f["number"], !n.isEmpty else { return nil }
        if revealNumber { return n }
        return n.count <= 4 ? n : String(repeating: "•", count: min(n.count - 4, 6)) + n.suffix(4)
    }

    /// Loyalty-card style: groups of four, all but the last group hidden.
    private var cardNumber: String {
        guard let n = f["number"], !n.isEmpty else { return "" }
        return revealNumber || n.count <= 4 ? grouped(n) : "•••• •••• " + n.suffix(4)
    }

    private var holderName: String? {
        if let s = f["surname"], !s.isEmpty {
            return [s, f["givenNames"]].compactMap { $0 }.joined(separator: " ").uppercased()
        }
        return f["fullName"] ?? f["recipient"]
    }

    var body: some View {
        Group {
            switch item.type {
            case .passport: passportCover
            case .idCard: idCard
            case .driversLicense: licenceCard
            case .frequentFlyer: loyaltyCard
            case .address: envelope
            case .contact: businessCard
            case .other: plainCard
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: item.type == .passport ? 14 : 18, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
    }

    // MARK: Passport (cover)

    private var passportCover: some View {
        let country = f["issuingCountry"] ?? f["nationality"]
        let (top, bottom) = Country.passportCover(country)
        let gold = LinearGradient(colors: [Color(hex: 0xE9CF8A), Color(hex: 0xB8924A), Color(hex: 0xE4C77E)], startPoint: .topLeading, endPoint: .bottomTrailing)
        return ZStack {
            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            LeatherGrain().opacity(0.5)
            // Booklet spine
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                Spacer()
            }
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(country.map { Country.englishName($0).uppercased() } ?? "PASSPORT")
                        .font(.system(size: 12, weight: .semibold, design: .serif))
                        .tracking(2.2)
                        .lineLimit(1)
                    Spacer()
                    Text(item.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .opacity(0.85)
                        .lineLimit(1)
                }
                .padding(.top, 18)

                Spacer(minLength: 0)
                Image(systemName: "globe.asia.australia.fill")
                    .font(.system(size: 50, weight: .ultraLight))
                    .symbolRenderingMode(.monochrome)
                Text("PASSPORT")
                    .font(.system(size: 17, weight: .semibold, design: .serif))
                    .tracking(5)
                    .padding(.top, 10)
                Spacer(minLength: 0)

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let holderName { Text(holderName).font(.system(size: 11, weight: .semibold)).tracking(0.8).lineLimit(1) }
                        if let maskedNumber { Text(maskedNumber).font(.system(size: 11, weight: .medium, design: .monospaced)) }
                    }
                    Spacer()
                    EPassportMark().frame(width: 26, height: 17)
                }
                .padding(.bottom, 16)
            }
            .padding(.leading, 30)
            .padding(.trailing, 20)
            .foregroundStyle(gold)
        }
    }

    // MARK: ID card

    private var idCard: some View {
        let country = f["issuingCountry"] ?? f["nationality"]
        return ZStack {
            LinearGradient(colors: [Color(hex: 0xE6EEF5), Color(hex: 0xC9D9E8), Color(hex: 0xE9E2F0)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Guilloche(color: Color(hex: 0x5C7FA3)).opacity(0.22)
            VStack(alignment: .leading, spacing: 0) {
                cardHeader(title: "IDENTITY CARD", subtitle: country.map(Country.englishName), ink: Color(hex: 0x1F3550))
                Spacer(minLength: 8)
                HStack(alignment: .bottom, spacing: 14) {
                    PhotoSlot(tint: Color(hex: 0x5C7FA3))
                    VStack(alignment: .leading, spacing: 6) {
                        field("NAME", holderName)
                        HStack(spacing: 16) {
                            field("BORN", f["dateOfBirth"])
                            field("SEX", f["sex"])
                        }
                        field("NO.", maskedNumber, mono: true)
                    }
                    Spacer(minLength: 0)
                    Chip()
                }
                .foregroundStyle(Color(hex: 0x1F3550))
            }
            .padding(16)
        }
    }

    // MARK: Driving licence

    private var licenceCard: some View {
        let country = f["issuingCountry"]
        let place = [f["issuingRegion"], country.map(Country.englishName)].compactMap { $0 }.joined(separator: ", ")
        return ZStack {
            LinearGradient(colors: [Color(hex: 0xF3EFD9), Color(hex: 0xDDE8CF), Color(hex: 0xF0E3D3)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Guilloche(color: Color(hex: 0x6E8A4E)).opacity(0.22)
            VStack(alignment: .leading, spacing: 0) {
                cardHeader(title: "DRIVING LICENCE", subtitle: place.isEmpty ? nil : place, ink: Color(hex: 0x2F4020))
                Spacer(minLength: 8)
                HStack(alignment: .bottom, spacing: 14) {
                    PhotoSlot(tint: Color(hex: 0x6E8A4E))
                    VStack(alignment: .leading, spacing: 6) {
                        field("NAME", holderName)
                        HStack(spacing: 16) {
                            field("EXPIRES", f["expiryDate"])
                            field("CLASS", f["licenseClass"])
                        }
                        field("NO.", maskedNumber, mono: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "car.side.fill")
                        .font(.system(size: 22))
                        .opacity(0.5)
                }
                .foregroundStyle(Color(hex: 0x2F4020))
            }
            .padding(16)
        }
    }

    // MARK: Frequent flyer (metal card)

    private var loyaltyCard: some View {
        let tier = (f["tier"] ?? "").lowercased()
        let colors: [Color] =
            tier.contains("gold") || tier.contains("金") ? [Color(hex: 0xD9B867), Color(hex: 0xA57F35), Color(hex: 0xE3C67C)]
            : tier.contains("platinum") || tier.contains("白金") ? [Color(hex: 0xD6D9DE), Color(hex: 0x9EA3AB), Color(hex: 0xE1E3E7)]
            : tier.contains("silver") || tier.contains("银") ? [Color(hex: 0xC9CDD3), Color(hex: 0x8D939C), Color(hex: 0xD3D6DB)]
            : [Color(hex: 0x2A3442), Color(hex: 0x141A23), Color(hex: 0x2C3644)]
        let dark = colors == [Color(hex: 0x2A3442), Color(hex: 0x141A23), Color(hex: 0x2C3644)]
        let ink: Color = dark ? .white : Color(hex: 0x241C0E)
        return ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            BrushedMetal().opacity(dark ? 0.12 : 0.25)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text((f["program"] ?? f["airline"] ?? "FREQUENT FLYER").uppercased())
                        .font(.system(size: 14, weight: .bold))
                        .tracking(1.2)
                        .lineLimit(1)
                    Spacer()
                    if let t = f["tier"] {
                        Text(t.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1.5)
                    }
                }
                Spacer()
                HStack {
                    Chip()
                    Spacer()
                    Image(systemName: "airplane")
                        .font(.system(size: 26, weight: .light))
                        .opacity(0.6)
                }
                Spacer()
                Text(cardNumber)
                    .font(.system(size: 19, weight: .medium, design: .monospaced))
                    .tracking(1.5)
                    .shadow(color: .black.opacity(dark ? 0.6 : 0.25), radius: 0, x: 0.6, y: 0.8)
                HStack {
                    Text(holderName?.uppercased() ?? "")
                        .font(.system(size: 11.5, weight: .semibold))
                        .tracking(1)
                    Spacer()
                    if let a = f["airline"], f["program"] != nil { Text(a).font(.system(size: 11, weight: .medium)).opacity(0.8) }
                }
                .padding(.top, 6)
            }
            .foregroundStyle(ink)
            .padding(18)
        }
    }

    // MARK: Address (airmail envelope)

    private var envelope: some View {
        let lines = [f["recipient"], f["line1"], f["line2"],
                     [f["city"], f["state"], f["postalCode"]].compactMap { $0 }.joined(separator: " "),
                     Country.display(f["country"])]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return ZStack {
            Color(hex: 0xF7F1E3)
            AirmailBorder()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text(item.label)
                        .font(.system(size: 13, weight: .semibold, design: .serif))
                        .foregroundStyle(Color(hex: 0x3A3024))
                    Spacer()
                    Postmark().frame(width: 54, height: 54).offset(x: 14, y: 4)
                    Stamp()
                }
                Spacer(minLength: 4)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(lines.prefix(5).enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: i == 0 ? 15 : 13, weight: i == 0 ? .semibold : .regular, design: .serif))
                            .italic(i > 0)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(Color(hex: 0x1F2B4D))
                .padding(.leading, 40)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
        }
    }

    // MARK: Contact (business card)

    private var businessCard: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xFDFCF9), Color(hex: 0xF2F0EA)], startPoint: .top, endPoint: .bottom)
            PaperTexture().opacity(0.5)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(item.label.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(2)
                        .foregroundStyle(Color(hex: 0x8A857A))
                    Spacer()
                }
                Spacer()
                Text(f["fullName"] ?? "")
                    .font(.system(size: 22, weight: .regular, design: .serif))
                    .foregroundStyle(Color(hex: 0x1C1B1F))
                Rectangle().fill(Color(hex: 0xB8924A)).frame(width: 28, height: 1.5).padding(.vertical, 10)
                VStack(alignment: .leading, spacing: 4) {
                    if let p = f["phone"] { Label(p, systemImage: "phone") }
                    if let e = f["email"] { Label(e, systemImage: "envelope") }
                }
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(Color(hex: 0x4A463E))
            }
            .padding(22)
        }
    }

    // MARK: Other

    private var plainCard: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xEDEBF3), Color(hex: 0xDCD8E8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Guilloche(color: Color(hex: 0x6A5F8F)).opacity(0.18)
            VStack(alignment: .leading, spacing: 0) {
                cardHeader(title: item.label.uppercased(), subtitle: nil, ink: Color(hex: 0x2E2645))
                Spacer()
                if let maskedNumber {
                    Text(maskedNumber).font(.system(size: 19, weight: .medium, design: .monospaced)).foregroundStyle(Color(hex: 0x2E2645))
                }
                if let n = f["notes"] {
                    Text(n).font(.system(size: 12.5)).foregroundStyle(Color(hex: 0x2E2645).opacity(0.7)).lineLimit(2).padding(.top, 6)
                }
            }
            .padding(18)
        }
    }

    // MARK: Parts

    private func cardHeader(title: String, subtitle: String?, ink: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .heavy))
                    .tracking(1.6)
                if let subtitle {
                    Text(subtitle.uppercased())
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(1.2)
                        .opacity(0.7)
                }
            }
            Spacer()
            Text(item.label)
                .font(.system(size: 11.5, weight: .medium))
                .opacity(0.75)
                .lineLimit(1)
        }
        .foregroundStyle(ink)
    }

    private func field(_ label: String, _ value: String?, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 8, weight: .bold)).tracking(1).opacity(0.55)
            Text(value?.isEmpty == false ? value! : "—")
                .font(.system(size: 12.5, weight: .semibold, design: mono ? .monospaced : .default))
                .lineLimit(1)
        }
    }

    private func grouped(_ s: String) -> String {
        stride(from: 0, to: s.count, by: 4).map { i -> String in
            let start = s.index(s.startIndex, offsetBy: i)
            return String(s[start..<(s.index(start, offsetBy: 4, limitedBy: s.endIndex) ?? s.endIndex)])
        }.joined(separator: " ")
    }
}

// MARK: - Passport data page (detail)

/// The photo page, with a real MRZ computed from the fields.
struct PassportDataPage: View {
    let item: PersonalInfoItem
    let revealNumber: Bool

    private var f: [String: String] { item.fields }
    private let ink = Color(hex: 0x2A2A38)

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xF4EEF3), Color(hex: 0xE5EDF2), Color(hex: 0xF2ECE0)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Guilloche(color: Color(hex: 0x8C6E9E)).opacity(0.2)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PASSPORT").font(.system(size: 12, weight: .heavy)).tracking(2)
                        Text(Country.englishName(f["issuingCountry"] ?? f["nationality"] ?? "").uppercased())
                            .font(.system(size: 9.5, weight: .semibold)).tracking(1.2).opacity(0.7)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("PASSPORT NO.").font(.system(size: 7.5, weight: .bold)).tracking(0.8).opacity(0.55)
                        Text(number).font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(Color(hex: 0x9C2A2A))
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    PhotoSlot(tint: Color(hex: 0x8C6E9E)).frame(width: 74, height: 94)
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        GridRow {
                            row("SURNAME", f["surname"]?.uppercased())
                            row("GIVEN NAMES", f["givenNames"]?.uppercased())
                        }
                        GridRow {
                            row("NATIONALITY", f["nationality"].map { Country.isCode($0) ? Country.alpha3($0) : $0 })
                            row("SEX", f["sex"])
                        }
                        GridRow {
                            row("DATE OF BIRTH", f["dateOfBirth"])
                            row("PLACE OF BIRTH", f["placeOfBirth"]?.uppercased())
                        }
                        GridRow {
                            row("DATE OF ISSUE", f["issueDate"])
                            row("DATE OF EXPIRY", f["expiryDate"])
                        }
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                if let lines = MRZ.passport(f) {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(lines, id: \.self) { line in
                            Text(revealNumber ? line : maskMRZ(line))
                                .font(.system(size: 11.6, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                        }
                    }
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.35))
                }
            }
            .foregroundStyle(ink)
            .padding(16)
        }
        .aspectRatio(125.0 / 88.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
    }

    private var number: String {
        guard let n = f["number"], !n.isEmpty else { return "—" }
        return revealNumber || n.count <= 4 ? n : String(repeating: "•", count: n.count - 4) + n.suffix(4)
    }

    private func maskMRZ(_ line: String) -> String {
        guard let n = f["number"], n.count > 4, line.hasPrefix(n.uppercased().prefix(9)) else { return line }
        let hide = min(n.count, 9) - 4
        return String(repeating: "•", count: hide) + line.dropFirst(hide)
    }

    private func row(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 7.5, weight: .bold)).tracking(0.8).opacity(0.55)
            Text(value?.isEmpty == false ? value! : "—").font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
        }
    }
}

// MARK: - Decorations

/// Fine interference lines, the anti-forgery pattern printed on ID documents.
struct Guilloche: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            for k in 0..<22 { ctx.stroke(Self.wave(k, in: size), with: .color(color), lineWidth: 0.5) }
            let center = CGPoint(x: size.width * 0.78, y: size.height * 0.42)
            for r in stride(from: CGFloat(12), through: 70, by: 5) {
                ctx.stroke(Self.rosette(radius: r, around: center), with: .color(color), lineWidth: 0.4)
            }
        }
        .allowsHitTesting(false)
    }

    // Everything in CGFloat, a step at a time: older Xcodes give up on the mixed one-line versions.
    private static func wave(_ index: Int, in size: CGSize) -> Path {
        let k = CGFloat(index)
        let phase: CGFloat = k * 0.42
        let amp: CGFloat = 10 + CGFloat(index % 5) * 3
        let baseY: CGFloat = size.height * (0.1 + k / 26)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: baseY))
        var x: CGFloat = 0
        while x <= size.width {
            let slow: CGFloat = amp * sin(x / 34 + phase)
            let fast: CGFloat = 4 * sin(x / 9 + phase * 2)
            path.addLine(to: CGPoint(x: x, y: baseY + slow + fast))
            x += 3
        }
        return path
    }

    private static func rosette(radius: CGFloat, around center: CGPoint) -> Path {
        var path = Path()
        for i in 0...180 {
            let t: CGFloat = CGFloat(i) / 180 * 2 * .pi
            let r: CGFloat = radius + 3 * sin(t * 12)
            let point = CGPoint(x: center.x + r * cos(t), y: center.y + r * sin(t))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// Pebbled texture for a passport cover.
private struct LeatherGrain: View {
    var body: some View {
        Canvas { ctx, size in
            var rng = SeededRandom(seed: 7)
            for _ in 0..<900 {
                let x = rng.next() * size.width, y = rng.next() * size.height, r = 0.6 + rng.next() * 1.2
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                         with: .color(rng.next() > 0.5 ? .white.opacity(0.05) : .black.opacity(0.12)))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct BrushedMetal: View {
    var body: some View {
        Canvas { ctx, size in
            var rng = SeededRandom(seed: 3)
            var y = 0.0
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)),
                         with: .color(rng.next() > 0.5 ? .white.opacity(0.5) : .black.opacity(0.25)))
                y += 1.5 + rng.next() * 1.5
            }
        }
        .allowsHitTesting(false)
    }
}

private struct PaperTexture: View {
    var body: some View {
        Canvas { ctx, size in
            var rng = SeededRandom(seed: 11)
            for _ in 0..<500 {
                let x = rng.next() * size.width, y = rng.next() * size.height
                ctx.fill(Path(CGRect(x: x, y: y, width: 0.8, height: 0.8)), with: .color(.black.opacity(0.06)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Red-white-blue diagonal stripes around an airmail envelope.
private struct AirmailBorder: View {
    var body: some View {
        Canvas { ctx, size in
            let band: CGFloat = 7
            let stripe: CGFloat = 12
            let colors = [Color(hex: 0xC8333A), Color.clear, Color(hex: 0x2C4A8C), Color.clear]
            var full = Path(CGRect(origin: .zero, size: size))
            full.addRect(CGRect(x: band, y: band, width: size.width - band * 2, height: size.height - band * 2))
            ctx.clip(to: full, style: FillStyle(eoFill: true))
            var i = 0
            var x = -size.height
            while x < size.width + size.height {
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x + stripe, y: 0))
                p.addLine(to: CGPoint(x: x + stripe - size.height, y: size.height))
                p.addLine(to: CGPoint(x: x - size.height, y: size.height))
                ctx.fill(p, with: .color(colors[i % 4]))
                x += stripe
                i += 1
            }
        }
        .allowsHitTesting(false)
    }
}

private struct Stamp: View {
    var body: some View {
        ZStack {
            Rectangle().fill(Color.white)
            Rectangle().fill(Color(hex: 0xE7B04A)).padding(4)
            Image(systemName: "house.fill").font(.system(size: 16)).foregroundStyle(Color(hex: 0x8A4B12))
        }
        .frame(width: 40, height: 48)
        .overlay(Rectangle().stroke(Color(hex: 0xD8D0BF), style: StrokeStyle(lineWidth: 2, dash: [2, 2])))
        .rotationEffect(.degrees(3))
    }
}

private struct Postmark: View {
    var body: some View {
        ZStack {
            Circle().stroke(Color(hex: 0x3A3A48).opacity(0.35), lineWidth: 1.2)
            Circle().stroke(Color(hex: 0x3A3A48).opacity(0.35), lineWidth: 0.8).padding(6)
            VStack(spacing: 0) {
                ForEach(0..<4) { _ in
                    WaveLine().stroke(Color(hex: 0x3A3A48).opacity(0.3), lineWidth: 0.9).frame(width: 70, height: 6)
                }
            }
            .offset(x: -40)
        }
        .rotationEffect(.degrees(-12))
        .allowsHitTesting(false)
    }
}

private struct WaveLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        var x = rect.minX
        while x <= rect.maxX {
            p.addLine(to: CGPoint(x: x, y: rect.midY + sin(x / 4) * rect.height / 2))
            x += 1
        }
        return p
    }
}

/// The ePassport symbol: a chip between two bars.
private struct EPassportMark: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 1).frame(width: w, height: h * 0.14).offset(y: -h * 0.43)
                RoundedRectangle(cornerRadius: 1).frame(width: w, height: h * 0.14).offset(y: h * 0.43)
                Circle().stroke(lineWidth: h * 0.12).frame(width: h * 0.55, height: h * 0.55)
                Rectangle().frame(width: w * 0.55, height: h * 0.12)
            }
            .frame(width: w, height: h)
        }
    }
}

/// A smart-card contact chip.
private struct Chip: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0xE8D08F), Color(hex: 0xB8954B), Color(hex: 0xDFC27A)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Path { p in
                p.move(to: CGPoint(x: 0, y: 12)); p.addLine(to: CGPoint(x: 38, y: 12))
                p.move(to: CGPoint(x: 0, y: 18)); p.addLine(to: CGPoint(x: 38, y: 18))
                p.move(to: CGPoint(x: 13, y: 0)); p.addLine(to: CGPoint(x: 13, y: 30))
                p.move(to: CGPoint(x: 25, y: 0)); p.addLine(to: CGPoint(x: 25, y: 30))
            }
            .stroke(Color(hex: 0x8A6A2A).opacity(0.6), lineWidth: 0.8)
        }
        .frame(width: 38, height: 30)
    }
}

private struct PhotoSlot: View {
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.14))
            Image(systemName: "person.fill")
                .resizable()
                .scaledToFit()
                .padding(.horizontal, 10)
                .padding(.top, 14)
                .foregroundStyle(tint.opacity(0.45))
                .clipped()
        }
        .frame(width: 62, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6_364_136_223_846_793_005 &+ 1 }
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
}
