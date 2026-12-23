private import SerenaCore

/// CLDR plural category selected for cardinal or ordinal quantities.
@frozen
public enum PluralCategory: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case zero = 0
  case one = 1
  case two = 2
  case few = 3
  case many = 4
  case other = 5
}

/// Grammatical plural rule kind.
@frozen
public enum PluralType: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case cardinal = 0
  case ordinal = 1
}

/// CLDR LDML Part 3 plural operands extracted from an integer, decimal, or numeric string.
@frozen
package struct PluralOperands: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Absolute value of the source number (`n`).
  package let n: Double

  /// Integer digits of `n` (`i`).
  package let i: UInt64

  /// Number of visible fraction digits including trailing zeros (`v`).
  package let v: Int

  /// Number of visible fraction digits excluding trailing zeros (`w`).
  package let w: Int

  /// Visible fraction digits including trailing zeros (`f`).
  package let f: Int64

  /// Visible fraction digits excluding trailing zeros (`t`).
  package let t: Int64

  /// Exact integer value of CLDR `n`, ignoring visible zeros but never truncating a fraction.
  var integralN: UInt64? { f == 0 ? i : nil }

  /// Compact decimal exponent (`e`, `0` for standard numbers).
  package let e: Int

  @inlinable
  package init(n: Double, i: UInt64, v: Int, w: Int, f: Int64, t: Int64, e: Int = 0) {
    self.n = n.isFinite ? abs(n) : 0.0
    self.i = i
    self.v = max(v, 0)
    self.w = max(w, 0)
    self.f = max(f, 0)
    self.t = max(t, 0)
    self.e = max(e, 0)
  }

  /// Creates exact integer operands (`v == 0, f == 0`).
  @inlinable
  package init(integer value: Int) {
    let magnitude = UInt64(value.magnitude)
    self.init(n: Double(magnitude), i: magnitude, v: 0, w: 0, f: 0, t: 0)
  }

  /// Retain visible trailing zeros in v and f, but exclude them from w and t.
  init?(_ quantity: DecimalFormatter.RoundedDecimal) {
    guard let integer = quantity.integer else { return nil }
    var trimmed = quantity.fraction
    var digits = quantity.digits
    while digits > 0 && trimmed % 10 == 0 {
      trimmed /= 10
      digits -= 1
    }
    self.init(
      n: quantity.magnitude, i: integer, v: quantity.digits, w: digits,
      f: quantity.fraction, t: trimmed
    )
  }

  /// Parses an ASCII decimal string preserving visible trailing zeros (`"1.00"` -> `v = 2`).
  package init?(parsing string: String) {
    let trimmed = string.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    let bytes = Array(trimmed.utf8)
    var idx = 0
    if bytes[0] == 0x2D || bytes[0] == 0x2B { idx += 1 }
    guard idx < bytes.count else { return nil }

    var intVal: UInt64 = 0
    var hasIntDigit = false
    while idx < bytes.count && bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
      hasIntDigit = true
      let d = UInt64(bytes[idx] - 0x30)
      guard intVal <= (UInt64.max - d) / 10 else { return nil }
      intVal = intVal * 10 + d
      idx += 1
    }

    var vCount = 0
    var wCount = 0
    var fVal: Int64 = 0
    var tVal: Int64 = 0
    var hasFracDigit = false
    if idx < bytes.count && bytes[idx] == 0x2E {
      idx += 1
      while idx < bytes.count && bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
        hasFracDigit = true
        let d = Int64(bytes[idx] - 0x30)
        vCount += 1
        guard fVal <= (Int64.max - d) / 10 else { return nil }
        fVal = fVal * 10 + d
        idx += 1
      }
      tVal = fVal
      wCount = vCount
      while wCount > 0 && tVal % 10 == 0 {
        tVal /= 10
        wCount -= 1
      }
    }
    guard idx == bytes.count && (hasIntDigit || hasFracDigit) else { return nil }
    guard let parsedDouble = Double(trimmed), parsedDouble.isFinite else { return nil }
    self.init(n: parsedDouble, i: intVal, v: vCount, w: wCount, f: fVal, t: tVal)
  }
}

/// Pure-Swift CLDR cardinal and ordinal plural rule evaluator covering 40+ locales.
public enum PluralRules {
  /// Selects the CLDR plural category for an integer count.
  public static func select(
    _ count: Int,
    locale: LocaleID,
    type: PluralType = .cardinal
  ) -> PluralCategory {
    select(operands: PluralOperands(integer: count), locale: locale, type: type)
  }

  /// Selects the CLDR category for the visible decimal digits. By default, round to at most
  /// three places and trim trailing zeros. An explicit count fixes the number of visible places.
  public static func select(
    _ value: Double,
    fractionDigits: Int? = nil,
    locale: LocaleID,
    type: PluralType = .cardinal
  ) -> PluralCategory {
    let formatter = DecimalFormatter(
      locale: locale, minimumFractionDigits: fractionDigits, maximumFractionDigits: fractionDigits
    )
    return select(rounded: formatter.rounded(value), locale: locale, type: type)
  }

  static func select(
    rounded quantity: DecimalFormatter.RoundedDecimal, locale: LocaleID, type: PluralType
  ) -> PluralCategory {
    guard let operands = PluralOperands(quantity) else { return .other }
    return select(operands: operands, locale: locale, type: type)
  }

  /// Selects the CLDR plural category for precomputed `PluralOperands`.
  package static func select(
    operands op: PluralOperands,
    locale: LocaleID,
    type: PluralType = .cardinal
  ) -> PluralCategory {
    switch type {
    case .cardinal:
      return selectCardinal(op, locale: locale)
    case .ordinal:
      return selectOrdinal(op, locale: locale)
    }
  }

  // MARK: - Cardinal Rules

  private static func selectCardinal(_ op: PluralOperands, locale: LocaleID) -> PluralCategory {
    switch locale.language {
    case "en", "de", "nl", "sv", "fi", "et", "gl", "sw", "ur":
      return (op.i == 1 && op.v == 0) ? .one : .other
    case "no", "nb", "nn", "el", "hu", "bg", "tr", "eu", "af", "sq", "ta", "te", "ml", "ne", "mr":
      return op.integralN == 1 ? .one : .other
    case "da":
      return (op.integralN == 1 || (op.t != 0 && op.i <= 1)) ? .one : .other
    case "it", "ca":
      return cardinalRomanceStrictOne(op)
    case "es":
      if op.n == 1.0 { return .one }
      return isMillionMany(op) ? .many : .other
    case "fr":
      if op.i == 0 || op.i == 1 { return .one }
      return isMillionMany(op) ? .many : .other
    case "pt":
      if locale.region == "PT" {
        return cardinalRomanceStrictOne(op)
      }
      if op.i == 0 || op.i == 1 { return .one }
      return isMillionMany(op) ? .many : .other
    case "hi", "bn", "fa", "gu", "kn", "zu":
      return (op.i == 0 || op.n == 1.0) ? .one : .other
    case "is":
      let i10 = op.i % 10
      let i100 = op.i % 100
      let t10 = op.t % 10
      let t100 = op.t % 100
      if (op.t == 0 && i10 == 1 && i100 != 11) || (op.t != 0 && t10 == 1 && t100 != 11) {
        return .one
      }
      return .other
    case "ru", "uk":
      guard op.v == 0 else { return .other }
      return cardinalEastSlavic(op.i)
    case "be":
      guard let n = op.integralN else { return .other }
      return cardinalEastSlavic(n)
    case "sr", "hr", "bs":
      return cardinalSouthSlavic(op)
    case "pl":
      return cardinalPolish(op)
    case "cs", "sk":
      return cardinalCzechSlovak(op)
    case "ar":
      return cardinalArabic(op)
    case "he":
      if (op.i == 1 && op.v == 0) || (op.i == 0 && op.v != 0) { return .one }
      if op.i == 2 && op.v == 0 { return .two }
      return .other
    case "cy":
      return cardinalWelsh(op)
    case "ga":
      return cardinalIrish(op)
    case "lt":
      return cardinalLithuanian(op)
    case "lv":
      return cardinalLatvian(op)
    case "ro":
      if op.i == 1 && op.v == 0 { return .one }
      if op.v != 0 || op.n == 0.0 || (op.i != 1 && (1...19).contains(op.i % 100)) { return .few }
      return .other
    case "sl":
      if op.v == 0 && op.i % 100 == 1 { return .one }
      if op.v == 0 && op.i % 100 == 2 { return .two }
      if (op.v == 0 && (3...4).contains(op.i % 100)) || op.v != 0 { return .few }
      return .other
    case "mt":
      return cardinalMaltese(op)
    case "ja", "zh", "ko", "th", "vi", "id", "ms", "my", "km", "lo", "jv", "su", "bo", "dz":
      return .other
    default:
      return (op.i == 1 && op.v == 0) ? .one : .other
    }
  }

  private static func isMillionMany(_ op: PluralOperands) -> Bool {
    op.e == 0 && op.i != 0 && op.i % 1_000_000 == 0 && op.v == 0
  }

  private static func cardinalRomanceStrictOne(_ op: PluralOperands) -> PluralCategory {
    if op.i == 1 && op.v == 0 { return .one }
    return isMillionMany(op) ? .many : .other
  }

  private static func cardinalEastSlavic(_ n: UInt64) -> PluralCategory {
    let mod10 = n % 10
    let mod100 = n % 100
    if mod10 == 1 && mod100 != 11 { return .one }
    if (2...4).contains(mod10) && !(12...14).contains(mod100) { return .few }
    if mod10 == 0 || (5...9).contains(mod10) || (11...14).contains(mod100) { return .many }
    return .other
  }

  private static func cardinalSouthSlavic(_ op: PluralOperands) -> PluralCategory {
    let i10 = op.i % 10
    let i100 = op.i % 100
    let f10 = op.f % 10
    let f100 = op.f % 100
    if (op.v == 0 && i10 == 1 && i100 != 11) || (op.v != 0 && f10 == 1 && f100 != 11) {
      return .one
    }
    if (op.v == 0 && (2...4).contains(i10) && !(12...14).contains(i100))
      || (op.v != 0 && (2...4).contains(f10) && !(12...14).contains(f100))
    {
      return .few
    }
    return .other
  }

  private static func cardinalPolish(_ op: PluralOperands) -> PluralCategory {
    guard op.v == 0 else { return .other }
    if op.i == 1 { return .one }
    let mod10 = op.i % 10
    let mod100 = op.i % 100
    if (2...4).contains(mod10) && !(12...14).contains(mod100) { return .few }
    if (op.i != 1 && (0...1).contains(mod10)) || (5...9).contains(mod10)
      || (12...14).contains(mod100)
    {
      return .many
    }
    return .other
  }

  private static func cardinalCzechSlovak(_ op: PluralOperands) -> PluralCategory {
    if op.i == 1 && op.v == 0 { return .one }
    if (2...4).contains(op.i) && op.v == 0 { return .few }
    if op.v != 0 { return .many }
    return .other
  }

  private static func cardinalArabic(_ op: PluralOperands) -> PluralCategory {
    guard let n = op.integralN else { return .other }
    if n == 0 { return .zero }
    if n == 1 { return .one }
    if n == 2 { return .two }
    let mod100 = n % 100
    if (3...10).contains(mod100) { return .few }
    if (11...99).contains(mod100) { return .many }
    return .other
  }

  private static func cardinalWelsh(_ op: PluralOperands) -> PluralCategory {
    if op.n == 0.0 { return .zero }
    if op.n == 1.0 { return .one }
    if op.n == 2.0 { return .two }
    if op.n == 3.0 { return .few }
    if op.n == 6.0 { return .many }
    return .other
  }

  private static func cardinalIrish(_ op: PluralOperands) -> PluralCategory {
    guard let n = op.integralN else { return .other }
    if n == 1 { return .one }
    if n == 2 { return .two }
    if (3...6).contains(n) { return .few }
    if (7...10).contains(n) { return .many }
    return .other
  }

  private static func cardinalLithuanian(_ op: PluralOperands) -> PluralCategory {
    guard let n = op.integralN else { return .many }
    if (11...19).contains(n % 100) { return .other }
    let mod10 = n % 10
    if mod10 == 1 { return .one }
    if (2...9).contains(mod10) { return .few }
    return .other
  }

  private static func cardinalLatvian(_ op: PluralOperands) -> PluralCategory {
    if let n = op.integralN {
      if n % 10 == 0 || (11...19).contains(n % 100) { return .zero }
      return n % 10 == 1 ? .one : .other
    }
    if op.v == 2 && (11...19).contains(op.f % 100) { return .zero }
    return op.f % 10 == 1 ? .one : .other
  }

  private static func cardinalMaltese(_ op: PluralOperands) -> PluralCategory {
    guard let n = op.integralN else { return .other }
    if n == 1 { return .one }
    if n == 2 { return .two }
    let mod100 = n % 100
    if n == 0 || (3...10).contains(mod100) { return .few }
    if (11...19).contains(mod100) { return .many }
    return .other
  }

  // MARK: - Ordinal Rules

  private static func selectOrdinal(_ op: PluralOperands, locale: LocaleID) -> PluralCategory {
    guard let nInt = op.integralN else { return .other }
    let mod10 = nInt % 10
    let mod100 = nInt % 100
    switch locale.language {
    case "en":
      if mod10 == 1 && mod100 != 11 { return .one }
      if mod10 == 2 && mod100 != 12 { return .two }
      if mod10 == 3 && mod100 != 13 { return .few }
      return .other
    case "fr", "ga", "ro", "vi", "fil":
      return nInt == 1 ? .one : .other
    case "sq":
      if nInt == 1 { return .one }
      return (mod10 == 4 && mod100 != 14) ? .many : .other
    case "sv":
      return (mod10 == 1 || mod10 == 2) && mod100 != 11 && mod100 != 12 ? .one : .other
    case "it":
      return (nInt == 8 || nInt == 11 || nInt == 80 || nInt == 800) ? .many : .other
    case "ca":
      if nInt == 1 || nInt == 3 { return .one }
      if nInt == 2 { return .two }
      if nInt == 4 { return .few }
      return .other
    case "cy":
      if nInt == 0 || nInt == 7 || nInt == 8 || nInt == 9 { return .zero }
      if nInt == 1 { return .one }
      if nInt == 2 { return .two }
      if nInt == 3 || nInt == 4 { return .few }
      if nInt == 5 || nInt == 6 { return .many }
      return .other
    case "uk":
      return (mod10 == 3 && mod100 != 13) ? .few : .other
    case "hu":
      return (nInt == 1 || nInt == 5) ? .one : .other
    case "hi", "gu":
      if nInt == 1 { return .one }
      if nInt == 2 || nInt == 3 { return .two }
      if nInt == 4 { return .few }
      if nInt == 6 { return .many }
      return .other
    default:
      return .other
    }
  }
}
