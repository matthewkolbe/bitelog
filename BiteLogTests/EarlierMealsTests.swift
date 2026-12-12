import Foundation
import Testing
@testable import BiteLog

/// Leftovers and repeats (past_entries, leftovers), the tracked nutrients,
/// and filling in nutrients added after items were logged.
@MainActor
struct EarlierMealsTests {
    let foods: FoodDB
    let log: LogDB
    let logger: Logger
    let tmp = FileManager.default.temporaryDirectory
    let utc = TimeZone(identifier: "UTC")!
    /// Saturday evening, and Sunday lunch.
    let saturday = ISO8601DateFormatter().date(from: "2026-12-05T19:40:00Z")!
    let sunday = ISO8601DateFormatter().date(from: "2026-12-06T12:30:00Z")!

    init() throws {
        foods = try FoodDB(usda: try #require(Bundle.main.url(forResource: "fdc", withExtension: "db")),
                           custom: tmp.appendingPathComponent("custom-\(UUID()).db"))
        log = try LogDB(path: tmp.appendingPathComponent("log-\(UUID()).db").path)
        logger = Logger(foods: foods, log: log, brain: try Brain.bundled(), client: LLMClient(),
                        profiles: try ProfileStore(file: tmp.appendingPathComponent("p-\(UUID()).json")))
    }

    typealias Script = LoggerTests.Script

    func run(_ text: String, _ script: Script, at date: Date) async throws -> LogDB.Entry {
        let id = try await ask(text, script, at: date)
        return try #require(try log.entry(id))
    }

    /// The tool loop on a new entry, for what the model was sent: a script
    /// ending in nothing_to_log leaves no entry to read.
    @discardableResult
    func ask(_ text: String, _ script: Script, at date: Date) async throws -> Int64 {
        let id = try log.addEntry(text: text, at: date, tz: utc)
        try await logger.run(id) { try script.send($0, $1) }
        return id
    }

    /// Saturday's pan of stir fry, a quarter of it eaten.
    func cookStirFry() async throws -> LogDB.Entry {
        try await run("made a stir fry, 400 g chicken, 300 g broccoli, 2 tbsp olive oil, the pan was 900 g, I ate a quarter",
                      Script([[("log_food", #"""
                        {"items": [
                          {"fdc_id": 171077, "said": "chicken breast", "grams": 100, "basis": "weighed"},
                          {"fdc_id": 170379, "said": "broccoli", "grams": 75, "basis": "weighed"},
                          {"fdc_id": 171413, "said": "olive oil", "amount": 0.5, "unit": "tbsp", "basis": "portion"}],
                         "meal": "dinner", "summary": "a quarter of the pan"}
                        """#)]]), at: saturday)
    }

    func left(_ leftovers: String, items: String = "") -> Script {
        Script([[("log_food", #"{"items": [\#(items)], "leftovers": [\#(leftovers)], "summary": ""}"#)]])
    }

    @Test func pastEntriesLabelsTheDays() async throws {
        let cooked = try await cookStirFry()
        let s = Script([[("past_entries", #"{"query": "stir fry"}"#)], [("nothing_to_log", #"{"reason": "test"}"#)]])
        try await ask("200 g of last night's stir fry", s, at: sunday)
        #expect(s.requests[0].tools.map(\.name).contains("past_entries"))
        let r = try #require(try s.results(2).first)
        #expect(r["today"] == "Sunday 2026-12-06")
        let entries = try #require(r["entries"]?.array)
        #expect(entries.count == 1)
        let e = entries[0]
        #expect(e["entry_id"]?.int == Int(cooked.id))
        #expect(e["day"] == "yesterday, Saturday 2026-12-05")
        #expect(e["time"] == "19:40")
        #expect(e["meal"] == "dinner")
        #expect(e["said"]?.string?.hasPrefix("made a stir fry") == true)
        let items = try #require(e["items"]?.array)
        #expect(items.map { $0["item_id"]?.int } == cooked.items.map { Int($0.id) })
        #expect(items.map { $0["grams"]?.double } == [100, 75, 6.8])

        let none = Script([[("past_entries", #"{"query": "lasagna"}"#)], [("nothing_to_log", #"{"reason": "test"}"#)]])
        try await ask("the lasagna", none, at: sunday)
        #expect(try none.results(2).first?["entries"] == [])
        #expect(try none.results(2).first?["note"]?.string?.hasPrefix("no logged entries with those words") == true)
    }

    /// Days before the window, entries recorded after this one, and the entry
    /// itself are left out.
    @Test func pastEntriesWindow() async throws {
        let grapes = #"{"fdc_id": 2263890, "said": "grapes", "grams": 100, "basis": "weighed"}"#
        let old = try await run("grapes", Script([[("log_food", #"{"items": [\#(grapes)], "summary": ""}"#)]]),
                                at: saturday.addingTimeInterval(-5 * 86_400))
        let recent = try await run("grapes", Script([[("log_food", #"{"items": [\#(grapes)], "summary": ""}"#)]]), at: saturday)
        let later = try await run("grapes", Script([[("log_food", #"{"items": [\#(grapes)], "summary": ""}"#)]]),
                                  at: sunday.addingTimeInterval(3600))
        let s = Script([[("past_entries", "{}")], [("past_entries", #"{"days_back": 6}"#)], [("nothing_to_log", #"{"reason": "test"}"#)]])
        try await ask("same as yesterday", s, at: sunday)
        func ids(_ n: Int) throws -> [Int] { try (s.results(n).last?["entries"]?.array ?? []).compactMap { $0["entry_id"]?.int } }
        #expect(try ids(2) == [Int(recent.id)])
        #expect(try ids(3) == [Int(recent.id), Int(old.id)])
        #expect(!(try ids(3)).contains(Int(later.id)))
    }

    @Test func leftoversScaleTheEarlierItems() async throws {
        let cooked = try await cookStirFry()
        let e = try await run("450 g of last night's stir fry", left(#"""
            {"said": "leftover stir fry", "entry_id": \#(cooked.id), "share": 2, "basis": "weighed", "note": "half the pan"}
            """#), at: sunday)
        #expect(e.status == .done)
        #expect(e.items.map(\.fdcID) == cooked.items.map(\.fdcID))
        #expect(e.items.map(\.grams) == cooked.items.map { pyRound($0.grams * 2, 1) })
        for (now, then) in zip(e.items, cooked.items) {
            #expect(now.values["kcal"]! == then.values["kcal"]!.map { $0 * 2 })
            #expect(now.dish == "leftover stir fry")
            #expect(now.basis == "weighed")
        }
        #expect(e.items.map(\.note) == ["half the pan", nil, nil])
    }

    /// Some of an earlier entry's items, alongside fresh ones; versions carry over.
    @Test func leftoversOfSomeItems() async throws {
        let plate = try await run("rice and dark chocolate", Script([[("log_food", #"""
            {"items": [{"fdc_id": 168877, "said": "rice", "grams": 100, "basis": "weighed"},
                       {"fdc_id": 170273, "said": "90% chocolate", "grams": 30, "basis": "weighed",
                        "version": {"why": "90% cacao", "per_100g": {"fat_g": 50, "carb_g": 32.1, "sugar_g": 14}}}],
             "summary": ""}
            """#)]]), at: saturday)
        let choc = plate.items[1]
        let e = try await run("milk and half of yesterday's chocolate", left(#"""
            {"said": "yesterday's chocolate", "entry_id": \#(plate.id), "item_ids": [\#(choc.id)], "share": 0.5, "basis": "estimated"}
            """#, items: #"{"fdc_id": 171265, "said": "milk", "grams": 100, "basis": "weighed"}"#), at: sunday)
        #expect(e.items.map(\.fdcID) == [171265, 170273])
        #expect(e.items[1].grams == 15)
        #expect(e.items[1].adjust == choc.adjust)
        #expect(e.items[1].values["fat_g"]! == choc.values["fat_g"]!.map { $0 / 2 })
    }

    @Test func leftoverErrorsGoBackToTheModel() async throws {
        let cooked = try await cookStirFry()
        func call(_ l: String) -> [(String, String)] {
            [("log_food", #"{"items": [], "leftovers": [\#(l)], "summary": ""}"#)]
        }
        let s = Script([
            call(#"{"said": "x", "entry_id": \#(cooked.id), "basis": "weighed"}"#),
            call(#"{"said": "x", "entry_id": \#(cooked.id), "share": 1}"#),
            call(#"{"said": "x", "entry_id": 9999, "share": 1, "basis": "weighed"}"#),
            call(#"{"said": "x", "entry_id": \#(cooked.id), "item_ids": [1234567], "share": 1, "basis": "weighed"}"#),
            call(#"{"said": "x", "entry_id": \#(cooked.id), "share": 30, "basis": "weighed"}"#),
            [("log_food", #"{"items": [], "summary": ""}"#)],
            [("nothing_to_log", #"{"reason": "test"}"#)],
        ])
        try await ask("leftovers", s, at: sunday)
        func err(_ n: Int) throws -> String { try #require(try s.results(n).last?["error"]?.string) }
        #expect(try err(2) == "leftovers 0 (x): share is required: the amount eaten now / the amount that entry's items were, more than 0")
        #expect(try err(3) == "leftovers 0 (x): basis must be weighed, portion or estimated")
        #expect(try err(4) == "leftovers 0 (x): no logged entry 9999; use an entry_id from past_entries")
        #expect(try err(5).hasPrefix("leftovers 0 (x): entry \(cooked.id) has no item 1234567"))
        #expect(try err(6) == "leftovers 0 (x): that is 30.0x what entry \(cooked.id) logged; check share")
        #expect(try err(7) == "items is empty; use nothing_to_log if nothing was eaten")
    }

    /// An edit lists leftover items with what they came from, and keeps it when
    /// the model repeats them.
    @Test func editsKeepTheLeftoverLabel() async throws {
        let cooked = try await cookStirFry()
        let e = try await run("last night's stir fry", left(#"""
            {"said": "leftover stir fry", "entry_id": \#(cooked.id), "share": 1, "basis": "estimated"}
            """#), at: sunday)
        try log.requestEdit(e.id, "it was 150 g of chicken")
        let s = Script([[("log_food", #"""
            {"items": [{"fdc_id": 171077, "said": "chicken breast", "grams": 150, "basis": "weighed", "leftover_of": "leftover stir fry"}],
             "summary": "more chicken"}
            """#)]])
        try await logger.run(e.id) { try s.send($0, $1) }
        guard case .user(let parts) = s.requests[0].messages[1], case .text(let said) = parts[0] else {
            Issue.record("no user message"); return
        }
        #expect(said.contains(#"{"fdc_id": 171077, "said": "chicken breast", "grams": 100, "basis": "estimated", "leftover_of": "leftover stir fry"}"#))
        #expect(try log.entry(e.id)?.items.map(\.dish) == ["leftover stir fry"])
    }

    @Test func trackedValues() {
        let none: Double? = nil
        let meat: FoodDB.Nutrients = ["carb_g": 0, "fiber_g": none, "sugar_g": none, "sodium_mg": 60]
        let grapes: FoodDB.Nutrients = ["carb_g": 20, "fiber_g": none, "sugar_g": 16, "sodium_mg": none]
        let bread: FoodDB.Nutrients = ["carb_g": 49, "fiber_g": 2.7, "sugar_g": 5.6, "sodium_mg": 490]
        #expect(Tracked.value("fiber_g", meat) == 0)
        #expect(Tracked.value("net_carb_g", meat) == 0)
        #expect(Tracked.value("fiber_g", grapes) == nil)
        #expect(Tracked.value("net_carb_g", grapes) == nil)
        #expect(Tracked.value("net_carb_g", bread) == 46.3)
        let picked = Tracked.picked("sodium_mg,net_carb_g,bogus")
        #expect(picked.map(\.key) == ["net_carb_g", "sodium_mg"])
        #expect(Tracked.summary(picked, [meat, grapes, bread]) == "Net carbs ≥ 46.3 g · Sodium ≥ 550 mg")
        #expect(Tracked.summary(picked, [grapes]) == "Net carbs no data · Sodium no data")
        #expect(Tracked.toggled("sodium_mg", "fiber_g") == "fiber_g,sodium_mg")
        #expect(Tracked.toggled("fiber_g,sodium_mg", "fiber_g") == "sodium_mg")
    }

    /// The day's totals count what's unknown instead of adding it as 0, by the
    /// same rules as one food's value.
    @Test func totalsCountTheUnknown() async throws {
        let e = try await run("grapes, chicken, milk", Script([[("log_food", #"""
            {"items": [{"fdc_id": 2263890, "said": "grapes", "grams": 100, "basis": "weighed"},
                       {"fdc_id": 171077, "said": "chicken", "grams": 100, "basis": "weighed"},
                       {"fdc_id": 171265, "said": "milk", "grams": 100, "basis": "weighed"}], "summary": ""}
            """#)]]), at: saturday)
        let t = try log.totals(day: e.day)
        #expect(t.items == 3)
        #expect(t.unknown["fiber_g"] == 1)
        #expect(t.unknown["net_carb_g"] == 1)
        #expect(t.unknown["calcium_mg"] == 0)
        #expect(t["net_carb_g"] == 4.8)
        let calcium = e.items.map { ($0.values["calcium_mg"] ?? nil)! }.reduce(0, +)
        #expect(t["calcium_mg"] == calcium)
        #expect(e.items.first?.values["calcium_mg"] == 10.17)
        let day = try #require(try log.days(limit: 5).first)
        #expect(day.totals == t)
    }

    /// A log from before calcium and potassium: opened, they're computed from
    /// each item's food and grams, once.
    @Test func olderLogsGetTheNewNutrients() async throws {
        let path = tmp.appendingPathComponent("old-\(UUID()).db").path
        let old = try SQLite(path: path, readOnly: false)
        let oldKeys = ["kcal", "protein_g", "fat_g", "carb_g", "fiber_g", "sugar_g", "sat_fat_g", "sodium_mg", "cholesterol_mg"]
        try old.execute("""
            CREATE TABLE entry (id INTEGER PRIMARY KEY, created_at REAL NOT NULL, tz TEXT NOT NULL, day TEXT NOT NULL,
              audio TEXT, photo TEXT, text TEXT, transcript TEXT, status TEXT NOT NULL, reply TEXT, error TEXT, meal TEXT,
              model TEXT, edits TEXT, pending_edit TEXT);
            CREATE TABLE item (id INTEGER PRIMARY KEY, entry_id INTEGER NOT NULL, ord INTEGER NOT NULL, fdc_id INTEGER NOT NULL,
              description TEXT NOT NULL, said TEXT, grams REAL NOT NULL, basis TEXT NOT NULL, note TEXT, adjust TEXT,
              \(oldKeys.map { "\($0) REAL" }.joined(separator: ", ")));
            INSERT INTO entry(id, created_at, tz, day, status) VALUES (1, 0, 'UTC', '2026-11-01', 'done');
            INSERT INTO item(id, entry_id, ord, fdc_id, description, grams, basis, kcal) VALUES (1, 1, 0, 171265, 'Milk', 250, 'weighed', 152.5);
            """)
        let opened = try LogDB(path: path)
        #expect(opened.unfilled == ["calcium_mg", "potassium_mg"])
        try opened.fillUnfilled(from: foods)
        let item = try #require(try opened.entry(1)?.items.first)
        #expect(item.values["calcium_mg"] == 282.5)
        #expect(item.values["potassium_mg"] == 330)
        #expect(item.values["kcal"] == 152.5)
        #expect(try LogDB(path: path).unfilled == [])
    }

    /// Custom foods from before calcium and potassium: recipes get them from
    /// their ingredients; label foods stay unknown.
    @Test func olderRecipesGetTheNewNutrients() throws {
        let url = tmp.appendingPathComponent("oldcustom-\(UUID()).db")
        let old = try SQLite(path: url.path, readOnly: false)
        let oldKeys = ["kcal", "protein_g", "fat_g", "carb_g", "fiber_g", "sugar_g", "sat_fat_g", "sodium_mg", "cholesterol_mg"]
        try old.execute("""
            CREATE TABLE food (fdc_id INTEGER PRIMARY KEY, description TEXT NOT NULL, aliases TEXT NOT NULL DEFAULT '',
              serving_label TEXT, serving_g REAL NOT NULL, \(oldKeys.map { "\($0) REAL" }.joined(separator: ", ")),
              hidden INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL DEFAULT (datetime('now')),
              kind TEXT NOT NULL DEFAULT 'label', recipe TEXT);
            INSERT INTO food(fdc_id, description, serving_g, kcal, protein_g, fat_g, carb_g, kind) VALUES (-1, 'Bar', 40, 400, 10, 20, 45, 'label');
            INSERT INTO food(fdc_id, description, serving_g, kcal, protein_g, fat_g, carb_g, kind, recipe) VALUES
              (-2, 'Milk and grapes', 200, 70, 2, 2, 12, 'recipe',
               '{"text": "", "cooked_g": null, "ingredients": [{"fdc_id": 171265, "grams": 100}, {"fdc_id": 2263890, "grams": 100}]}');
            """)
        let opened = try FoodDB(usda: try #require(Bundle.main.url(forResource: "fdc", withExtension: "db")), custom: url)
        // (113 + 10.17) mg in 200 g
        #expect(try opened.food(-2).per100g["calcium_mg"] == 61.59)
        #expect(try opened.food(-2).per100g["potassium_mg"] == 180.7)
        #expect(try opened.food(-1).per100g["calcium_mg"] == .some(nil))
    }

    // MARK: - live: a real model finds and scales the earlier meal
    // TEST_RUNNER_BITELOG_LIVE=http://<server>:<port>/v1 xcodebuild … test

    func live(_ text: String, at date: Date) async throws -> (LogDB.Entry, [String]) {
        let p = LoggerTests.liveProfile()
        var tools: [String] = []
        let id = try log.addEntry(text: text, at: date, tz: utc)
        do {
            try await logger.run(id) { req, w in
                if case .tool(_, let c)? = req.messages.last { print("\tRESULT \(c.prefix(400))") }
                let reply = try await logger.client.send(req, via: p, onWait: w)
                tools += reply.calls.map(\.name)
                for c in reply.calls { print("\tCALL \(c.name) \(c.arguments)") }
                return reply
            }
        } catch {
            print("LIVE FAILED\t\(text): \(error)")
            throw error
        }
        let e = try #require(try log.entry(id))
        let lines: [String] = e.items.map { i in
            let kcal = Int((i.values["kcal"] ?? nil) ?? 0)
            return "\(i.said ?? "") = \(i.description) \(fmt(i.grams)) g, \(kcal) kcal, from \(i.dish ?? "-") \(i.note ?? "")"
        }
        print("LIVE\t\(text)\n\ttools: \(tools)\n\t" + lines.joined(separator: "\n\t") + "\n\t\(e.reply ?? e.error ?? "")")
        return (e, tools)
    }

    /// A pan cooked and weighed, a third eaten; the next day, 200 g of it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BITELOG_LIVE"] != nil), .timeLimit(.minutes(15)))
    func liveLeftoversOfAWeighedPan() async throws {
        let (pan, _) = try await live("Made a chicken stir fry for dinner: 400 g chicken breast, 300 g broccoli and 2 tbsp "
                                      + "olive oil. The whole pan came out to 900 g and I ate about a third of it.", at: saturday)
        #expect(pan.status == .done)
        // a third of each ingredient
        #expect(abs(pan.items.reduce(0) { $0 + $1.grams } - (700 + 27) / 3) < 3, "\(pan.items.map(\.grams))")
        let (left, tools) = try await live("200 grams of last night's stir fry", at: sunday)
        #expect(tools.contains("past_entries"))
        #expect(Set(left.items.map(\.fdcID)) == Set(pan.items.map(\.fdcID)))
        // 200 g of the 300 g eaten then
        let want = pan.kcal * 200 / 300
        #expect(abs(left.kcal - want) / want < 0.02, "\(left.kcal) kcal, wanted \(want)")
    }

    /// One dish logged as one food; later, part of what was left.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BITELOG_LIVE"] != nil), .timeLimit(.minutes(15)))
    func liveLeftoversOfOneFood() async throws {
        let (bowl, _) = try await live("A big bowl of beef chili with beans for dinner, about 450 grams.", at: saturday)
        #expect(bowl.items.count == 1)
        let (left, tools) = try await live("For lunch I finished yesterday's chili, about 250 grams.", at: sunday)
        #expect(tools.contains("past_entries"))
        #expect(left.items.map(\.fdcID) == bowl.items.map(\.fdcID))
        #expect(abs(left.items.reduce(0) { $0 + $1.grams } - 250) < 1)
    }
}
