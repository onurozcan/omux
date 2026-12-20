import Foundation

/// Templates use the same validated, editable plan as a generated brief.
enum CreativeTemplate: String, CaseIterable, Identifiable {
    case campaign = "Marketing campaign"
    case drama = "Short drama"
    case social = "Social calendar"
    case film = "Short film"
    case story = "Story series"
    case teaser = "Voiceover teaser"

    var id: Self { self }
    var icon: String {
        switch self {
        case .campaign: "megaphone"
        case .drama: "theatermasks"
        case .social: "calendar"
        case .film: "film"
        case .story: "book"
        case .teaser: "waveform"
        }
    }
    var example: String {
        switch self {
        case .campaign: "Launch our neighborhood coffee subscription to remote workers. Use email and Instagram to drive free tastings."
        case .drama: "A 30-episode vertical mystery. A courier receives a voicemail from tomorrow with a different address every night."
        case .social: "Create 7 daily posts for an independent bookstore. Mix staff picks, reader questions and behind-the-scenes moments."
        case .film: "A three-minute silent film about two strangers trading notes through a broken ticket machine. One location, one evening."
        case .story: "Write 5 connected chapters about a cartographer who discovers a city that disappears whenever she draws it."
        case .teaser: "The last train arrives at midnight. This time, someone steps off."
        }
    }
    var unit: String? {
        switch self {
        case .drama: "Episode"
        case .social: "Post"
        case .story: "Chapter"
        default: nil
        }
    }
    var defaultCount: Int {
        switch self {
        case .drama: 30
        case .social: 7
        case .story: 5
        default: 1
        }
    }

    static func suggest(for brief: String) -> Self? {
        let text = brief.lowercased()
        if text.range(of: #"\b(implement|debug|refactor|unit tests?|bug fix|endpoint|api|codebase|css|html|swift|component|website)\b"#, options: .regularExpression) != nil { return nil }
        func mentions(_ phrases: String...) -> Bool { phrases.contains { text.contains($0) } }
        if mentions("short drama", "vertical drama", "episode", "microdrama", "kısa dizi", "bölüm") { return .drama }
        if mentions("marketing", "campaign", "product launch", "pazarlama", "kampanya") { return .campaign }
        if mentions("social media", "content calendar", "social calendar", "daily posts", "instagram posts", "sosyal medya") { return .social }
        if mentions("short film", "film production", "shot list", "kısa film") { return .film }
        if mentions("story series", "storytelling", "chapters", "short story", "hikaye") { return .story }
        if mentions("voiceover teaser") { return .teaser }
        return nil
    }

    func count(in text: String) -> Int {
        guard unit != nil else { return 1 }
        let units = self == .social ? "days?|posts?|gün(lük)?|gönderi" : self == .story ? "chapters?|stories|bölüm" : "episodes?|parts?|bölüm(lük)?"
        let pattern = #"\b\d{1,3}[\s–-]*(daily\s+|short\s+)?("# + units + #")\b"#
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
              let number = Int(text[match].prefix(while: \.isNumber)) else { return defaultCount }
        return min(100, max(1, number))
    }

    func plan(count: Int) -> FlowBlueprint {
        var nodes = [FlowBlueprint.Node]()
        @discardableResult
        func add(_ kind: FlowKind, _ name: String, _ instructions: String, after: [Int] = [], seconds: Int? = nil) -> Int {
            nodes.append(.init(name: name, kind: kind, instructions: instructions, dependsOn: after,
                               iterations: kind == .loop ? count : nil, seconds: seconds))
            return nodes.count
        }
        func clip(image: Int, voice: Int, score: Int, length: Int, reviewFirst: Bool = false) -> Int {
            var inputs = [image, voice, score]
            if reviewFirst {
                inputs = [add(.approval, "Check the mix", "Preview the artwork, narration and music. Check that the words fit in \(length) seconds.", after: inputs)]
            }
            // With no text input the image passes through without a second caption.
            return add(.video, "Portrait cut", "{{input}}", after: inputs, seconds: length)
        }
        switch self {
        case .campaign:
            let positioning = add(.writing, "Audience & positioning", "Identify one audience, its unmet need, the offer, proof points and a measurable conversion goal. Separate assumptions from facts. Flag claims that need evidence.")
            let strategy = add(.approval, "Choose a direction", "Confirm the audience, offer and call to action. Leave constraints for the copywriters.", after: [positioning])
            let copy = add(.writing, "Launch copy", "Write a landing page hero, launch email with two subject lines, and three social posts. Use a consistent CTA and only supported claims.", after: [strategy])
            let schedule = add(.writing, "Channel plan", "Build a seven-day launch table with channel, audience, asset, owner, KPI and one experiment. Include a tracking checklist.", after: [strategy, copy])
            let headline = add(.writing, "Ad headline", "Write only the strongest campaign headline in at most seven words. Plain text.", after: [copy])
            let spot = add(.writing, "Ad script", "Write only the spoken copy for a 15-second ad in at most 28 words. Finish with the CTA. No markdown or stage directions.", after: [copy])
            let art = add(.image, "Campaign artwork", "{{input}}", after: [headline])
            let voice = add(.voice, "Ad narration", "{{input}}", after: [spot])
            let music = add(.music, "Soundtrack", "Bright, upbeat", after: [strategy], seconds: 15)
            let cut = clip(image: art, voice: voice, score: music, length: 15)
            add(.approval, "Launch review", "Check the ad, channel calendar, claims, links and copy. Approve the package for manual publication.", after: [cut, copy, schedule])
        case .drama:
            let bible = add(.writing, "Series bible", "Define the hook, central dilemma, character voices, visual motifs and continuity rules for a \(count)-episode vertical drama. Keep locations practical.")
            let arc = add(.writing, "Season arc", "Map exactly \(count) numbered episodes. For each, give the opening image, twist and cliffhanger. Resolve the central question in the finale.", after: [bible])
            let greenlight = add(.approval, "Greenlight the series", "Check the ending, episode count and continuity before writing scripts.", after: [arc, bible])
            let episodes = add(.loop, "Episodes", "Episode", after: [greenlight])
            let script = add(.writing, "Episode scripts", "Write {{item}} of {{total}} as a 30-second vertical drama. Follow the approved arc and previous episode. Include a hook, shots, dialogue, sound and an ending beat.", after: [episodes])
            let narration = add(.writing, "Voice scripts", "Adapt the matching script into a voice track of at most 56 words. Return spoken words only, without character names or directions.", after: [script])
            let signoff = add(.approval, "Approve scripts", "Check the dialogue and timing of the full batch before rendering.", after: [narration, script])
            let art = add(.image, "Episode covers", "{{item}}\n{{brief}}", after: [signoff])
            let voice = add(.voice, "Table reads", "{{input}}", after: [signoff])
            let theme = add(.music, "Series theme", "Dark, tense, cinematic", after: [greenlight], seconds: 30)
            let cuts = clip(image: art, voice: voice, score: theme, length: 30)
            let guide = add(.collect, "Continuity report", "Read the scripts in episode order. List unresolved threads, conflicting details and suggested pickups with episode numbers.", after: [script])
            add(.approval, "Review season", "Watch the portrait previews and check the continuity report before delivery.", after: [cuts, guide])
        case .social:
            let schedule = add(.writing, "Editorial calendar", "Plan \(count) numbered posts. Vary the audience need, hook, format, publication slot and goal for each entry.")
            let approved = add(.approval, "Check calendar", "Confirm the dates, topics and audience before drafting the batch.", after: [schedule])
            let batch = add(.loop, "Post batch", "Post", after: [approved])
            let copy = add(.writing, "Captions", "Write {{item}} of {{total}} from the calendar. Start with a one-line hook, then a caption and a single CTA. Avoid repeating previous posts.", after: [batch])
            let visuals = add(.image, "Post artwork", "{{input}}", after: [copy])
            let calendar = add(.collect, "Publishing sheet", "Read all captions. Make an ordered table of post number, channel, caption, proposed date and accessibility notes.", after: [copy, schedule])
            add(.approval, "Editorial review", "Compare artwork to captions, check dates and approve for manual scheduling.", after: [visuals, calendar])
        case .film:
            let script = add(.writing, "Screenplay", "Write a producible short screenplay with scene headings, action and dialogue. Respect the requested runtime and resources.")
            let approval = add(.approval, "Script lock", "Review pacing, cast and locations. Note any production constraints.", after: [script])
            let camera = add(.writing, "Shot list", "Prepare a shot list with scene number, framing, movement, duration, props, lighting and sound.", after: [approval])
            let plan = add(.writing, "Call sheet", "Group shots by setup and location. List crew roles, cast calls, equipment, permissions and a fallback plan. Mark missing details.", after: [camera, approval])
            let cue = add(.music, "Temp score", "Soft cinematic piano", after: [approval], seconds: 30)
            add(.approval, "Production check", "Review the shot list, call sheet and temp track before the shoot.", after: [camera, plan, cue])
        case .story:
            let outline = add(.writing, "Story map", "Outline \(count) chapters and a satisfying conclusion. Establish viewpoint, character goals and the rules of the world.")
            let approval = add(.approval, "Check story map", "Confirm the voice, arc and ending before drafting.", after: [outline])
            let chapters = add(.loop, "Chapters", "Chapter", after: [approval])
            let pages = add(.writing, "Chapter drafts", "Write {{item}} of {{total}} in 400–600 words. Follow the outline, read the previous chapter if available and preserve continuity.", after: [chapters])
            let edit = add(.collect, "Editorial notes", "Review all chapters in order. Identify discontinuities, pacing issues and specific line edits with chapter references.", after: [pages])
            add(.approval, "Read through", "Read the drafts and review editorial notes before sharing.", after: [pages, edit])
        case .teaser:
            let art = add(.image, "Title card", "{{brief}}")
            let voice = add(.voice, "Narration", "{{brief}}")
            let score = add(.music, "Underscore", "Gentle cinematic", seconds: 12)
            let cut = clip(image: art, voice: voice, score: score, length: 12, reviewFirst: true)
            add(.approval, "Watch teaser", "Check the 12-second portrait cut and approve the final file.", after: [cut])
        }
        return FlowBlueprint(title: rawValue, steps: nodes)
    }
}
