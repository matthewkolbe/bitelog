import Foundation

/// Nutrients beyond calories and macros that the user picks in Settings to see
/// in the day's totals, each entry and each food. Values come from the food
/// database like every other number; a food without one counts as unknown,
/// never as 0, and totals say how many foods they're missing.
enum Tracked {
    struct Nutrient: Identifiable, Equatable {
        let key: String
        let name: String
        let unit: String
        var id: String { key }
    }

    static let all: [Nutrient] = [
        .init(key: "fiber_g", name: "Fiber", unit: "g"),
        .init(key: "net_carb_g", name: "Net carbs", unit: "g"),
        .init(key: "sugar_g", name: "Sugar", unit: "g"),
        .init(key: "sodium_mg", name: "Sodium", unit: "mg"),
        .init(key: "calcium_mg", name: "Calcium", unit: "mg"),
        .init(key: "potassium_mg", name: "Potassium", unit: "mg"),
    ]

    /// UserDefaults key: the picked nutrients' keys, comma-separated.
    static let defaultsKey = "tracked"

    /// The picked nutrients, in `all`'s order.
    static func picked(_ stored: String) -> [Nutrient] {
        let keys = Set(stored.split(separator: ",").map(String.init))
        return all.filter { keys.contains($0.key) }
    }

    static func toggled(_ stored: String, _ key: String) -> String {
        var keys = Set(picked(stored).map(\.key))
        if !keys.insert(key).inserted { keys.remove(key) }
        return all.map(\.key).filter(keys.contains).joined(separator: ",")
    }

    /// One food's value, from its stored numbers. Fiber and sugar are part of
    /// the carbohydrate, so a food with 0 carbs has 0 of each even where USDA
    /// left them blank (meat, fish, oil); net carbs are carbs less fiber.
    static func value(_ key: String, _ v: FoodDB.Nutrients) -> Double? {
        func get(_ k: String) -> Double? { v[k] ?? nil }
        switch key {
        case "fiber_g", "sugar_g":
            return get("carb_g") == 0 ? 0 : get(key)
        case "net_carb_g":
            guard let carb = get("carb_g") else { return nil }
            if carb == 0 { return 0 }
            return get("fiber_g").map { max(0, carb - $0) }
        default:
            return get(key)
        }
    }

    /// `value` in SQL over the item table aliased `t`: NULL when unknown.
    static func sql(_ key: String, _ t: String = "i") -> String {
        switch key {
        case "fiber_g", "sugar_g":
            "(CASE WHEN \(t).carb_g = 0 THEN 0 ELSE \(t).\(key) END)"
        case "net_carb_g":
            "(CASE WHEN \(t).carb_g = 0 THEN 0 ELSE MAX(0, \(t).carb_g - \(t).fiber_g) END)"
        default:
            "\(t).\(key)"
        }
    }

    /// "Fiber 4.2 g · Sodium ≥ 640 mg" for these foods' numbers: ≥ when some
    /// of them have no value for it, "no data" when none has.
    static func summary(_ picked: [Nutrient], _ items: [FoodDB.Nutrients]) -> String? {
        guard !picked.isEmpty, !items.isEmpty else { return nil }
        return picked.map { n in
            let vals = items.map { value(n.key, $0) }
            return text(n, sum: vals.compactMap { $0 }.reduce(0, +), unknown: vals.count(where: { $0 == nil }), of: vals.count)
        }.joined(separator: " · ")
    }

    /// One nutrient's total over `of` foods, `unknown` of them without a value.
    static func text(_ n: Nutrient, sum: Double, unknown: Int, of: Int) -> String {
        if of > 0 && unknown == of { return "\(n.name) no data" }
        return "\(n.name) \(unknown > 0 ? "≥ " : "")\(text(n, sum))"
    }

    /// "1,240 mg", "12.5 g".
    static func text(_ n: Nutrient, _ v: Double) -> String {
        n.unit == "mg" ? "\(Int(v.rounded()).formatted()) mg" : "\(fmt(v)) g"
    }
}
