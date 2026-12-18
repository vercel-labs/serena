import SerenaCore
import SerenaLayout
import Testing
@testable import SerenaI18n
@testable import SerenaUI

@UIActor
private final class CapturedI18nState {
  var greeting: String = ""
  var pluralText: String = ""
  var localeID: String = ""
  var direction: LayoutDirection = .leftToRight
}

private struct I18nReaderView: View {
  let capture: CapturedI18nState
  let count: Int
  @Environment(\.i18n) private var i18n
  @Environment(\.layoutDirection) private var direction

  var body: some View {
    let greeting = i18n.message("greeting", arguments: ["name": "Ada"])
    let plural = i18n.plural("items", count: count)
    capture.greeting = greeting
    capture.pluralText = plural
    capture.localeID = i18n.locale.identifier
    capture.direction = direction
    return VStack(alignment: .leading, spacing: 4) {
      Text(greeting).id("i18n.greeting")
      Text(plural).id("i18n.plural")
    }
  }
}

@Suite("SerenaI18n Localization, Plurals, Formatters & Environment")
struct SerenaI18nTests {
  init() { ensureTestGPUBackendRegistered() }

  // MARK: - BCP-47 LocaleID, RTL, POSIX, & RFC 4647 Negotiation

  @Test("LocaleID parses and canonicalizes BCP-47 tags and detects RTL accurately")
  func localeParsingAndRTL() throws {
    let zh = try #require(LocaleID(parsing: "ZH_hans_cn"))
    #expect(zh.language == "zh")
    #expect(zh.script == "Hans")
    #expect(zh.region == "CN")
    #expect(zh.identifier == "zh-Hans-CN")
    #expect(!zh.isRightToLeft)

    let sr = try #require(LocaleID(parsing: "sr-latn-rs-valencia"))
    #expect(sr.language == "sr")
    #expect(sr.script == "Latn")
    #expect(sr.region == "RS")
    #expect(sr.variants == ["valencia"])
    #expect(sr.identifier == "sr-Latn-RS-valencia")

    let es419 = try #require(LocaleID(parsing: "es-419"))
    #expect(es419.region == "419")
    #expect(es419.identifier == "es-419")

    // Legacy subtag canonicalization.
    let iw = try #require(LocaleID(parsing: "iw-IL"))
    #expect(iw.language == "he")
    #expect(iw.isRightToLeft)

    // RTL language vs explicit LTR script override.
    #expect(LocaleID.ar.isRightToLeft)
    #expect(LocaleID.he.isRightToLeft)
    #expect(try #require(LocaleID(parsing: "fa-IR")).isRightToLeft)
    #expect(try #require(LocaleID(parsing: "ar-Latn")).isRightToLeft == false)
    #expect(try #require(LocaleID(parsing: "en-Arab")).isRightToLeft)

    // Malformed tags rejected.
    #expect(LocaleID(parsing: "") == nil)
    #expect(LocaleID(parsing: "123") == nil)
    #expect(LocaleID(parsing: "en--US") == nil)
    #expect(LocaleID(parsing: "en-!") == nil)
    #expect(LocaleID(parsing: "toolonglanguage") == nil)
  }

  @Test("LocaleID resolves POSIX env precedence and RFC 4647 negotiation chains")
  func posixAndNegotiation() throws {
    #expect(LocaleID.parsePOSIX("fr_CA.UTF-8")?.identifier == "fr-CA")
    #expect(LocaleID.parsePOSIX("sr_RS.UTF-8@latin")?.identifier == "sr-Latn-RS")
    #expect(LocaleID.parsePOSIX("C") == .enUS)
    #expect(LocaleID.parsePOSIX("POSIX") == .enUS)

    let fromLCAll = SerenaConfiguration.withValues([
      "LC_ALL": "de_AT.UTF-8",
      "LC_MESSAGES": "fr_FR.UTF-8",
      "LANG": "ja_JP.UTF-8",
    ]) { LocaleID.systemLocale() }
    #expect(fromLCAll.identifier == "de-AT")

    let fromLCMessages = SerenaConfiguration.withValues([
      "LC_ALL": "",
      "LC_MESSAGES": "fr_CA.UTF-8",
      "LANG": "ja_JP.UTF-8",
    ]) { LocaleID.systemLocale() }
    #expect(fromLCMessages.identifier == "fr-CA")

    let fromLang = SerenaConfiguration.withValues([
      "LC_ALL": "",
      "LC_MESSAGES": "",
      "LANG": "ja_JP.UTF-8",
    ]) { LocaleID.systemLocale() }
    #expect(fromLang.identifier == "ja-JP")

    let zhTW = try #require(LocaleID(parsing: "zh-TW"))
    let frCA = try #require(LocaleID(parsing: "fr-CA"))
    let enAU = try #require(LocaleID(parsing: "en-AU"))
    #expect(frCA.fallbackChain.map(\.identifier) == ["fr-CA", "fr"])

    let neg1 = LocaleID.negotiate(preferred: [frCA, .enUS], available: [.enUS, .fr])
    #expect(neg1 == .fr)

    let neg2 = LocaleID.negotiate(
      preferred: [zhTW], available: [.zhHans, .zhHant, .en], defaultLocale: .en
    )
    #expect(neg2 == .zhHant)

    let neg3 = LocaleID.negotiate(
      preferred: [enAU], available: [.deDE, .enUS], defaultLocale: .deDE
    )
    #expect(neg3 == .enUS)

    let neg4 = LocaleID.negotiate(
      preferred: [.ja], available: [.enUS, .deDE], defaultLocale: .enUS
    )
    #expect(neg4 == .enUS)
  }

  // MARK: - CLDR Cardinal & Ordinal Plural Rules

  @Test("CLDR cardinal plural rules match English, French, Russian, Polish, Arabic, Welsh, and CJK")
  func cldrCardinalPlurals() throws {
    // English: i == 1 && v == 0 -> .one; 1.0 (v == 1) -> .other.
    #expect(PluralRules.select(0, locale: .enUS) == .other)
    #expect(PluralRules.select(1, locale: .enUS) == .one)
    #expect(PluralRules.select(2, locale: .enUS) == .other)
    #expect(PluralRules.select(1.0, fractionDigits: 1, locale: .enUS) == .other)
    let ops10 = try #require(PluralOperands(parsing: "1.0"))
    #expect(ops10.i == 1 && ops10.v == 1 && ops10.w == 0 && ops10.f == 0)
    #expect(PluralRules.select(operands: ops10, locale: .enUS) == .other)

    // French: 0 and 1 -> .one; 2 -> .other; 1_000_000 -> .many.
    #expect(PluralRules.select(0, locale: .fr) == .one)
    #expect(PluralRules.select(1, locale: .fr) == .one)
    #expect(PluralRules.select(2, locale: .fr) == .other)
    #expect(PluralRules.select(1_000_000, locale: .fr) == .many)

    // Russian: 1/21 -> .one; 2/3/4/22 -> .few; 0/5/11/12/14/25 -> .many; 1.5 -> .other.
    #expect(PluralRules.select(1, locale: .ru) == .one)
    #expect(PluralRules.select(21, locale: .ru) == .one)
    #expect(PluralRules.select(2, locale: .ru) == .few)
    #expect(PluralRules.select(24, locale: .ru) == .few)
    #expect(PluralRules.select(0, locale: .ru) == .many)
    #expect(PluralRules.select(5, locale: .ru) == .many)
    #expect(PluralRules.select(11, locale: .ru) == .many)
    #expect(PluralRules.select(14, locale: .ru) == .many)
    #expect(PluralRules.select(1.5, locale: .ru) == .other)

    // Polish: 1 -> .one; 2/3/4/22 -> .few; 0/5/12/21 -> .many; 1.5 -> .other.
    #expect(PluralRules.select(1, locale: .pl) == .one)
    #expect(PluralRules.select(2, locale: .pl) == .few)
    #expect(PluralRules.select(22, locale: .pl) == .few)
    #expect(PluralRules.select(0, locale: .pl) == .many)
    #expect(PluralRules.select(12, locale: .pl) == .many)
    #expect(PluralRules.select(21, locale: .pl) == .many)
    #expect(PluralRules.select(1.5, locale: .pl) == .other)

    // Arabic 6-form CLDR: 0=zero, 1=one, 2=two, 3..10=few, 11..99=many, 100=other.
    #expect(PluralRules.select(0, locale: .ar) == .zero)
    #expect(PluralRules.select(1, locale: .ar) == .one)
    #expect(PluralRules.select(2, locale: .ar) == .two)
    #expect(PluralRules.select(3, locale: .ar) == .few)
    #expect(PluralRules.select(10, locale: .ar) == .few)
    #expect(PluralRules.select(11, locale: .ar) == .many)
    #expect(PluralRules.select(99, locale: .ar) == .many)
    #expect(PluralRules.select(100, locale: .ar) == .other)
    #expect(PluralRules.select(103, locale: .ar) == .few)
    #expect(PluralRules.select(1.5, locale: .ar) == .other)

    // Welsh 6-form CLDR: 0=zero, 1=one, 2=two, 3=few, 6=many, 4/5/7=other.
    #expect(PluralRules.select(0, locale: .cy) == .zero)
    #expect(PluralRules.select(1, locale: .cy) == .one)
    #expect(PluralRules.select(2, locale: .cy) == .two)
    #expect(PluralRules.select(3, locale: .cy) == .few)
    #expect(PluralRules.select(6, locale: .cy) == .many)
    #expect(PluralRules.select(4, locale: .cy) == .other)

    // Czech, Lithuanian, Latvian, Romanian, Irish, and other-only Asian locales.
    #expect(PluralRules.select(3, locale: .cs) == .few)
    #expect(PluralRules.select(1.5, locale: .cs) == .many)
    #expect(PluralRules.select(0, locale: LocaleID(language: "ro")) == .few)
    #expect(PluralRules.select(20, locale: LocaleID(language: "ro")) == .other)
    #expect(PluralRules.select(10, locale: LocaleID(language: "lv")) == .zero)
    #expect(PluralRules.select(7, locale: LocaleID(language: "ga")) == .many)
    #expect(PluralRules.select(2, locale: LocaleID(language: "lt")) == .few)
    #expect(PluralRules.select(1, locale: .ja) == .other)
    #expect(PluralRules.select(1, locale: .zhHans) == .other)
    #expect(PluralRules.select(1, locale: .ko) == .other)
  }

  @Test("CLDR ordinal plural rules match English, French, Swedish, Welsh, and Italian")
  func cldrOrdinalPlurals() {
    #expect(PluralRules.select(1, locale: .enUS, type: .ordinal) == .one)
    #expect(PluralRules.select(2, locale: .enUS, type: .ordinal) == .two)
    #expect(PluralRules.select(3, locale: .enUS, type: .ordinal) == .few)
    #expect(PluralRules.select(4, locale: .enUS, type: .ordinal) == .other)
    #expect(PluralRules.select(11, locale: .enUS, type: .ordinal) == .other)
    #expect(PluralRules.select(12, locale: .enUS, type: .ordinal) == .other)
    #expect(PluralRules.select(13, locale: .enUS, type: .ordinal) == .other)
    #expect(PluralRules.select(21, locale: .enUS, type: .ordinal) == .one)
    #expect(PluralRules.select(1, locale: .fr, type: .ordinal) == .one)
    #expect(PluralRules.select(2, locale: .fr, type: .ordinal) == .other)
    #expect(PluralRules.select(8, locale: .it, type: .ordinal) == .many)
    #expect(PluralRules.select(2, locale: LocaleID(language: "sv"), type: .ordinal) == .one)
    #expect(PluralRules.select(12, locale: LocaleID(language: "sv"), type: .ordinal) == .other)
    #expect(PluralRules.select(5, locale: .cy, type: .ordinal) == .many)
  }

  // MARK: - MessageCatalog, Static Lookup, Interpolation & Fallback Chaining

  @Test("MessageCatalog supports zero-alloc static lookups, single-pass interpolation, and plurals")
  func messageCatalogAndInterpolation() throws {
    let titleKey: MessageKey = "app.title"
    let greetingKey: MessageKey = "greeting"
    let itemsKey: MessageKey = "items"

    let enTable = MessageTable(
      staticMessages: [titleKey: "Serena Studio"],
      messages: [greetingKey: "Hello, {name}! {{literal}}"],
      plurals: [
        itemsKey: PluralMessage(one: "{count} item", other: "{count} items")
      ]
    )
    let frTable = MessageTable(
      staticMessages: [titleKey: "Studio Serena"],
      messages: [greetingKey: "Bonjour, {name}\u{202F}!"],
      plurals: [
        itemsKey: PluralMessage(
          one: "{count} \u{00E9}l\u{00E9}ment",
          other: "{count} \u{00E9}l\u{00E9}ments"
        )
      ]
    )
    let catalog = MessageCatalog(
      defaultLocale: .en,
      tables: [.en: enTable, .fr: frTable]
    )

    let frCA = try #require(LocaleID(parsing: "fr-CA"))
    let ctxFR = I18nContext(locale: frCA, catalog: catalog)
    #expect(ctxFR.staticMessage(for: titleKey)?.description == "Studio Serena")
    #expect(ctxFR.message(greetingKey, arguments: ["name": "Ada"]) == "Bonjour, Ada\u{202F}!")
    #expect(ctxFR.plural(itemsKey, count: 0) == "0 \u{00E9}l\u{00E9}ment")
    #expect(ctxFR.plural(itemsKey, count: 3) == "3 \u{00E9}l\u{00E9}ments")

    // Single-pass interpolation never double-expands argument values containing `{...}`.
    let ctxEN = I18nContext(locale: .enUS, catalog: catalog)
    let safe = ctxEN.message(greetingKey, arguments: ["name": "{injected}", "injected": "BAD"])
    #expect(safe == "Hello, {injected}! {literal}")
    #expect(ctxEN.plural(itemsKey, count: 1_234) == "1,234 items")

    // Fallback to default locale for unknown locale.
    let ctxJA = I18nContext(locale: .ja, catalog: catalog)
    #expect(ctxJA.staticMessage(for: titleKey)?.description == "Serena Studio")
    #expect(ctxJA.message("missing.key") == "missing.key")
  }
}

@Suite("SerenaI18n Formatters & Environment")
struct SerenaI18nFormattersAndEnvTests {
  init() { ensureTestGPUBackendRegistered() }

  // MARK: - Pure-Swift Formatters

  @Test("DecimalFormatter formats decimals, integers, currencies, percents, and edge cases")
  func decimalFormatterCoverage() throws {
    let enDec = DecimalFormatter(locale: .enUS, style: .decimal)
    #expect(enDec.format(1_234_567.89) == "1,234,567.89")
    #expect(enDec.format(-0.0) == "0")
    #expect(enDec.format(Double.nan) == "NaN")
    #expect(enDec.format(Double.infinity) == "\u{221E}")
    #expect(enDec.format(-Double.infinity) == "-\u{221E}")

    let deDec = DecimalFormatter(locale: .deDE, style: .decimal)
    #expect(deDec.format(1_234_567.89) == "1.234.567,89")

    let frDec = DecimalFormatter(locale: .frFR, style: .decimal)
    #expect(frDec.format(1_234.5) == "1\u{202F}234,5")

    let enIN = try #require(LocaleID(parsing: "en-IN"))
    #expect(DecimalFormatter(locale: enIN, style: .integer).format(1_234_567) == "12,34,567")

    let usd = DecimalFormatter(locale: .enUS, style: .currency, currencyCode: "USD")
    #expect(usd.format(1234.5) == "$1,234.50")
    let eur = DecimalFormatter(locale: .deDE, style: .currency, currencyCode: "EUR")
    #expect(eur.format(1234.5) == "1.234,50\u{00A0}\u{20AC}")
    let jpy = DecimalFormatter(locale: .ja, style: .currency, currencyCode: "JPY")
    #expect(jpy.format(1200) == "\u{00A5}1,200")
    let pctEN = DecimalFormatter(locale: .enUS, style: .percent, maximumFractionDigits: 1)
    #expect(pctEN.format(0.425) == "42.5%")
    let pctFR = DecimalFormatter(locale: .frFR, style: .percent)
    #expect(pctFR.format(0.5) == "50\u{00A0}%")
  }

  @Test("ListFormatter and RelativeTimeFormatter format major locales cleanly")
  func listAndRelativeTimeFormatters() {
    let enUSConj = ListFormatter(locale: .enUS, style: .conjunction)
    let enGBConj = ListFormatter(locale: .enGB, style: .conjunction)
    let enUSDisj = ListFormatter(locale: .enUS, style: .disjunction)
    let deConj = ListFormatter(locale: .de, style: .conjunction)
    let jaConj = ListFormatter(locale: .ja, style: .conjunction)
    #expect(enUSConj.format(["A", "B", "C"]) == "A, B, and C")
    #expect(enGBConj.format(["A", "B", "C"]) == "A, B and C")
    #expect(enUSDisj.format(["A", "B"]) == "A or B")
    #expect(deConj.format(["A", "B", "C"]) == "A, B und C")
    #expect(jaConj.format(["A", "B", "C"]) == "A\u{3001}B\u{3001}C")
    #expect(ListFormatter(locale: .enUS, style: .unit).format(["3 ft", "2 in"]) == "3 ft, 2 in")
    #expect(ListFormatter(locale: .enUS).format([]) == "")
    #expect(ListFormatter(locale: .enUS).format(["Solo"]) == "Solo")

    let enAuto = RelativeTimeFormatter(locale: .enUS, numeric: .auto)
    #expect(enAuto.format(-1, unit: .day) == "yesterday")
    #expect(enAuto.format(0, unit: .day) == "today")
    #expect(enAuto.format(1, unit: .day) == "tomorrow")
    #expect(enAuto.format(0, unit: .second) == "now")
    #expect(enAuto.format(-5, unit: .minute) == "5 minutes ago")
    #expect(enAuto.format(1, unit: .hour) == "in 1 hour")

    let enAlways = RelativeTimeFormatter(locale: .enUS, numeric: .always)
    #expect(enAlways.format(-1, unit: .day) == "1 day ago")
    #expect(enAlways.format(2, unit: .week) == "in 2 weeks")

    let deRel = RelativeTimeFormatter(locale: .de, numeric: .auto)
    #expect(deRel.format(-1, unit: .day) == "gestern")
    #expect(deRel.format(3, unit: .hour) == "in 3 Stunden")

    let frRel = RelativeTimeFormatter(locale: .fr, numeric: .auto)
    #expect(frRel.format(-2, unit: .day) == "il y a 2 jours")
    #expect(frRel.format(1, unit: .year) == "dans 1 an")

    let ruRel = RelativeTimeFormatter(locale: .ru, numeric: .always)
    let expectedRu = "2 \u{0434}\u{043D}\u{044F} \u{043D}\u{0430}\u{0437}\u{0430}\u{0434}"
    #expect(ruRel.format(-2, unit: .day) == expectedRu)
  }

  // MARK: - Environment Propagation & MemoryLayout Invariants

  @Test("@Environment(\\.i18n), .i18n(_:), .locale(_:) propagate cleanly within size budgets")
  @UIActor
  func environmentPropagationAndSizeBudgets() async throws {
    let pointerSize = unsafe MemoryLayout<UnsafeRawPointer>.size
    #expect(MemoryLayout<EnvironmentValues>.size == pointerSize)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)

    let catalog = MessageCatalog(
      defaultLocale: .en,
      tables: [
        .en: MessageTable(
          messages: ["greeting": "Hi {name}"],
          plurals: ["items": PluralMessage(one: "{count} file", other: "{count} files")]
        ),
        .ar: MessageTable(
          messages: ["greeting": "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627} {name}"],
          plurals: [
            "items": PluralMessage(
              zero: "0 \u{0645}\u{0644}\u{0641}",
              one: "\u{0645}\u{0644}\u{0641} \u{0648}\u{0627}\u{062D}\u{062F}",
              two: "\u{0645}\u{0644}\u{0641}\u{0627}\u{0646}",
              few: "{count} \u{0645}\u{0644}\u{0641}\u{0627}\u{062A}",
              many: "{count} \u{0645}\u{0644}\u{0641}\u{0627}",
              other: "{count} \u{0645}\u{0644}\u{0641}"
            )
          ]
        ),
      ]
    )

    let capture = CapturedI18nState()
    let host = await SerenaAppHost.start(
      root: I18nReaderView(capture: capture, count: 2)
        .locale(.ar)
        .i18n(I18nContext(locale: .enUS, catalog: catalog)),
      width: 320,
      height: 120
    )
    _ = try await host.commitAndRender(at: 0.0)
    // `.locale(.ar)` preserves the enclosing `.i18n(...)` catalog and syncs RTL layoutDirection.
    #expect(capture.localeID == "ar")
    #expect(capture.greeting == "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627} Ada")
    #expect(capture.pluralText == "\u{0645}\u{0644}\u{0641}\u{0627}\u{0646}")
    #expect(capture.direction == .rightToLeft)
  }

  @Test("Blocker 5: DecimalFormatter handles huge magnitudes, Int.min, NaN, and Inf cleanly")
  func decimalFormatterExtremeMagnitudes() {
    let dec = DecimalFormatter(locale: .enUS, style: .decimal)
    let cur = DecimalFormatter(locale: .enUS, style: .currency, currencyCode: "USD")
    let pct = DecimalFormatter(locale: .enUS, style: .percent)
    let intFmt = DecimalFormatter(locale: .enUS, style: .integer)

    for (val, isNeg) in [(1e308, false), (-1e308, true), (Double(UInt64.max), false)] {
      let decOut = dec.format(val)
      let curOut = cur.format(val)
      let pctOut = pct.format(val)
      #expect(!decOut.contains(","), "Unexpected grouping in scientific decimal: \(decOut)")
      #expect(!curOut.contains(","), "Unexpected grouping in scientific currency: \(curOut)")
      #expect(!curOut.hasSuffix(".00"), "Unexpected .00 on scientific currency: \(curOut)")
      #expect(!pctOut.lowercased().contains("inf"), "Unexpected inf% output: \(pctOut)")
      if isNeg {
        #expect(decOut.hasPrefix("-"))
        #expect(curOut.hasPrefix("-$"))
      } else {
        #expect(curOut.hasPrefix("$"))
      }
    }

    #expect(pct.format(1e308) == "\u{221E}")
    #expect(pct.format(-1e308) == "-\u{221E}")
    #expect(dec.format(.nan) == "NaN" && cur.format(.nan) == "NaN" && pct.format(.nan) == "NaN")
    #expect(dec.format(.infinity) == "\u{221E}" && cur.format(.infinity) == "\u{221E}")
    #expect(pct.format(.infinity) == "\u{221E}" && pct.format(-.infinity) == "-\u{221E}")
    #if _pointerBitWidth(_64)
      #expect(intFmt.format(Int.min) == "-9,223,372,036,854,775,808")
      #expect(dec.format(Int.min) == "-9,223,372,036,854,775,808")
      #expect(cur.format(Int.min) == "-$9,223,372,036,854,775,808.00")
      #expect(!pct.format(Int.min).contains(","))
    #else
      #expect(intFmt.format(Int.min) == "-2,147,483,648")
      #expect(dec.format(Int.min) == "-2,147,483,648")
      #expect(cur.format(Int.min) == "-$2,147,483,648.00")
      #expect(pct.format(Int.min) == "-214,748,364,800%")
    #endif
    #expect(!pct.format(Int.min).lowercased().contains("inf"))

    // Non-finite Double plural inputs resolve to `.other`, never `.zero` or `.one`.
    #expect(PluralRules.select(.nan, locale: .ar) == .other)
    #expect(PluralRules.select(.infinity, locale: .fr) == .other)
    #expect(PluralRules.select(-.infinity, locale: .cy) == .other)
  }

  @Test("RelativeTimeFormatter localizes all 12 languages across 7 units with no English leakage")
  func relativeTimeAllTwelveLanguagesZeroEnglishLeakage() {
    let locales: [LocaleID] = [
      .de, .fr, .es, .it, .pt, .nl, .ru, .pl, .ja, .zhHans, .ko, .ar,
    ]
    let englishOnlyNouns = [
      "second", "seconds", "hour", "hours", "day", "days",
      "weeks", "month", "months", "year", "years",
    ]

    for locale in locales {
      let formatter = RelativeTimeFormatter(locale: locale, numeric: .always)
      for unit in RelativeTimeUnit.allCases {
        for value in [-1, -2, -3, -11, 1, 2, 3, 11] {
          let formatted = formatter.format(value, unit: unit)
          #expect(!formatted.isEmpty, "Empty relative time for \(locale.identifier)")
          let tokens = formatted.split(separator: " ").map(String.init)
          for noun in englishOnlyNouns {
            #expect(
              !tokens.contains(noun),
              "English '\(noun)' leaked in \(locale.identifier) (\(value), \(unit)): \(formatted)"
            )
          }
          if locale.language != "fr" {
            #expect(
              !tokens.contains("minute") && !tokens.contains("minutes"),
              "English minute leaked into \(locale.identifier): \(formatted)"
            )
          }
          if locale.language != "nl" {
            #expect(
              !tokens.contains("week"),
              "English week leaked into \(locale.identifier): \(formatted)"
            )
          }
        }
      }
    }

    // Spot-check all 5 newly localized languages (it, pt, nl, ko, ar) + Arabic plural forms.
    let itFmt = RelativeTimeFormatter(locale: .it, numeric: .always)
    #expect(itFmt.format(-1, unit: .day) == "1 giorno fa")
    #expect(itFmt.format(-3, unit: .day) == "3 giorni fa")
    #expect(itFmt.format(2, unit: .hour) == "tra 2 ore")
    #expect(itFmt.format(1, unit: .year) == "tra 1 anno")

    let ptFmt = RelativeTimeFormatter(locale: .pt, numeric: .always)
    #expect(ptFmt.format(-1, unit: .month) == "h\u{00E1} 1 m\u{00EA}s")
    #expect(ptFmt.format(-3, unit: .day) == "h\u{00E1} 3 dias")
    #expect(ptFmt.format(2, unit: .week) == "em 2 semanas")

    let nlFmt = RelativeTimeFormatter(locale: .nl, numeric: .always)
    #expect(nlFmt.format(-1, unit: .week) == "1 week geleden")
    #expect(nlFmt.format(-3, unit: .week) == "3 weken geleden")
    #expect(nlFmt.format(-3, unit: .day) == "3 dagen geleden")
    #expect(nlFmt.format(5, unit: .hour) == "over 5 uur")
    #expect(nlFmt.format(2, unit: .year) == "over 2 jaar")

    let koFmt = RelativeTimeFormatter(locale: .ko, numeric: .always)
    #expect(koFmt.format(-3, unit: .day) == "3\u{C77C} \u{C804}")
    #expect(koFmt.format(4, unit: .hour) == "4\u{C2DC}\u{AC04} \u{D6C4}")
    #expect(koFmt.format(-2, unit: .month) == "2\u{AC1C}\u{C6D4} \u{C804}")

    let arFmt = RelativeTimeFormatter(locale: .ar, numeric: .always)
    #expect(arFmt.format(-1, unit: .day) == "\u{0642}\u{0628}\u{0644} 1 \u{064A}\u{0648}\u{0645}")
    #expect(
      arFmt.format(-2, unit: .day)
        == "\u{0642}\u{0628}\u{0644} 2 \u{064A}\u{0648}\u{0645}\u{064A}\u{0646}"
    )
    #expect(
      arFmt.format(-3, unit: .day) == "\u{0642}\u{0628}\u{0644} 3 \u{0623}\u{064A}\u{0627}\u{0645}"
    )
    #expect(
      arFmt.format(-11, unit: .day)
        == "\u{0642}\u{0628}\u{0644} 11 \u{064A}\u{0648}\u{0645}\u{064B}\u{0627}"
    )
    #expect(
      arFmt.format(100, unit: .day)
        == "\u{062E}\u{0644}\u{0627}\u{0644} 100 \u{064A}\u{0648}\u{0645}"
    )
  }
}
