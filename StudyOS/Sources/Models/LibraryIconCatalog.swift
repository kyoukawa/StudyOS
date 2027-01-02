import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Browseable SF Symbol categories for customizing StudyOS folders and documents.
enum LibraryIconCategory: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case subjects = "subjects"
    case scienceMath = "scienceMath"
    case readingWriting = "readingWriting"
    case organization = "organization"
    case timePlanning = "timePlanning"
    case general = "general"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subjects: return "学科与学习"
        case .scienceMath: return "数理科学"
        case .readingWriting: return "阅读写作"
        case .organization: return "整理标记"
        case .timePlanning: return "时间计划"
        case .general: return "通用灵感"
        }
    }

    var systemImage: String {
        switch self {
        case .subjects: return "graduationcap.fill"
        case .scienceMath: return "atom"
        case .readingWriting: return "doc.text.fill"
        case .organization: return "folder.fill"
        case .timePlanning: return "calendar"
        case .general: return "sparkles"
        }
    }

    var searchAliases: [String] {
        switch self {
        case .subjects: return ["subjects", "study", "academic", "学科", "学习"]
        case .scienceMath: return ["science", "math", "stem", "数理", "科学"]
        case .readingWriting: return ["reading", "writing", "notes", "阅读", "写作"]
        case .organization: return ["organization", "priority", "status", "整理", "标记", "优先"]
        case .timePlanning: return ["time", "planning", "schedule", "时间", "计划"]
        case .general: return ["general", "tools", "ideas", "通用", "灵感"]
        }
    }
}

/// Curated SF Symbol metadata supporting bilingual keyword search and category browsing.
struct LibrarySymbolItem: Identifiable, Hashable, Codable, Sendable {
    let systemImage: String
    let title: String
    let category: LibraryIconCategory
    let keywords: [String]

    var id: String { systemImage }

    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return true }
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return true }

        let searchableFields: [String] = [
            title.lowercased(),
            systemImage.lowercased(),
            category.title.lowercased()
        ] + category.searchAliases.map { $0.lowercased() } + keywords.map { $0.lowercased() }

        return tokens.allSatisfy { token in
            searchableFields.contains { $0.contains(token) }
        }
    }
}

/// Curated catalog of 84 iOS 17-compatible SF Symbols organized into 6 academic categories.
enum LibraryIconCatalog {
    static let subjectsItems: [LibrarySymbolItem] = [
        LibrarySymbolItem(systemImage: "book.closed.fill", title: "书本", category: .subjects, keywords: ["book", "chinese", "textbook", "语文", "教材", "课本"]),
        LibrarySymbolItem(systemImage: "books.vertical.fill", title: "书架", category: .subjects, keywords: ["books", "library", "shelf", "阅读", "收藏", "书库"]),
        LibrarySymbolItem(systemImage: "book.fill", title: "精读", category: .subjects, keywords: ["book", "reading", "open", "经典", "读书", "文学"]),
        LibrarySymbolItem(systemImage: "graduationcap.fill", title: "考试", category: .subjects, keywords: ["exam", "graduation", "cap", "school", "升学", "复习", "真题"]),
        LibrarySymbolItem(systemImage: "backpack.fill", title: "课程", category: .subjects, keywords: ["backpack", "course", "class", "school", "书包", "课堂"]),
        LibrarySymbolItem(systemImage: "studentdesk", title: "自习", category: .subjects, keywords: ["desk", "study", "classroom", "homework", "课桌", "作业"]),
        LibrarySymbolItem(systemImage: "textformat.abc", title: "英语", category: .subjects, keywords: ["english", "abc", "language", "vocabulary", "单词", "外语"]),
        LibrarySymbolItem(systemImage: "character.book.closed.fill", title: "词典", category: .subjects, keywords: ["dictionary", "kanji", "hanzi", "glossary", "语文", "汉字", "字典"]),
        LibrarySymbolItem(systemImage: "globe.asia.australia.fill", title: "地理", category: .subjects, keywords: ["geography", "earth", "globe", "asia", "地球", "人文"]),
        LibrarySymbolItem(systemImage: "globe.americas.fill", title: "世界", category: .subjects, keywords: ["world", "global", "geography", "globe", "国际", "全球"]),
        LibrarySymbolItem(systemImage: "map.fill", title: "地图", category: .subjects, keywords: ["map", "atlas", "terrain", "geography", "区域", "地形"]),
        LibrarySymbolItem(systemImage: "building.columns.fill", title: "历史", category: .subjects, keywords: ["history", "museum", "law", "politics", "政治", "人文", "法学"]),
        LibrarySymbolItem(systemImage: "music.note", title: "音乐", category: .subjects, keywords: ["music", "art", "melody", "乐理", "艺术"]),
        LibrarySymbolItem(systemImage: "paintpalette.fill", title: "美术", category: .subjects, keywords: ["art", "paint", "palette", "design", "绘画", "设计"]),
        LibrarySymbolItem(systemImage: "theatermasks.fill", title: "文学", category: .subjects, keywords: ["drama", "literature", "theater", "art", "戏剧", "语文"]),
        LibrarySymbolItem(systemImage: "brain.head.profile", title: "思维", category: .subjects, keywords: ["brain", "mind", "psychology", "logic", "脑图", "心理", "逻辑"])
    ]

    static let scienceMathItems: [LibrarySymbolItem] = [
        LibrarySymbolItem(systemImage: "function", title: "函数", category: .scienceMath, keywords: ["math", "function", "calculus", "fx", "数学", "微积分", "导数"]),
        LibrarySymbolItem(systemImage: "sum", title: "求和", category: .scienceMath, keywords: ["math", "sum", "sigma", "latex", "数学", "数列", "公式"]),
        LibrarySymbolItem(systemImage: "x.squareroot", title: "根号", category: .scienceMath, keywords: ["math", "root", "sqrt", "algebra", "数学", "代数", "方程"]),
        LibrarySymbolItem(systemImage: "percent", title: "统计", category: .scienceMath, keywords: ["math", "percent", "probability", "ratio", "概率", "百分比"]),
        LibrarySymbolItem(systemImage: "plus.forwardslash.minus", title: "算术", category: .scienceMath, keywords: ["math", "calculator", "arithmetic", "calculate", "计算", "四则"]),
        LibrarySymbolItem(systemImage: "ruler.fill", title: "几何", category: .scienceMath, keywords: ["math", "geometry", "ruler", "measure", "直尺", "测量"]),
        LibrarySymbolItem(systemImage: "angle", title: "角度", category: .scienceMath, keywords: ["math", "angle", "triangle", "trigonometry", "三角", "几何"]),
        LibrarySymbolItem(systemImage: "atom", title: "物理", category: .scienceMath, keywords: ["physics", "atom", "quantum", "science", "原子", "量子"]),
        LibrarySymbolItem(systemImage: "flask.fill", title: "化学", category: .scienceMath, keywords: ["chemistry", "chem", "flask", "lab", "烧瓶", "溶液"]),
        LibrarySymbolItem(systemImage: "testtube.2", title: "实验", category: .scienceMath, keywords: ["experiment", "lab", "tube", "chemistry", "biology", "试管", "化学"]),
        LibrarySymbolItem(systemImage: "leaf.fill", title: "生物", category: .scienceMath, keywords: ["biology", "bio", "plant", "nature", "生态", "植物", "细胞"]),
        LibrarySymbolItem(systemImage: "bolt.fill", title: "电磁", category: .scienceMath, keywords: ["physics", "electric", "energy", "power", "物理", "电学", "电路"]),
        LibrarySymbolItem(systemImage: "waveform.path.ecg", title: "波动", category: .scienceMath, keywords: ["wave", "signal", "physics", "oscillation", "物理", "波形", "信号"]),
        LibrarySymbolItem(systemImage: "chart.xyaxis.line", title: "图表", category: .scienceMath, keywords: ["chart", "graph", "plot", "data", "math", "函数图像", "折线", "曲线"]),
        LibrarySymbolItem(systemImage: "chart.bar.fill", title: "柱图", category: .scienceMath, keywords: ["chart", "bar", "statistics", "data", "统计", "数据", "直方图"]),
        LibrarySymbolItem(systemImage: "cpu.fill", title: "算法", category: .scienceMath, keywords: ["cs", "cpu", "computer", "algorithm", "chip", "信息", "计算机", "芯片"])
    ]

    static let readingWritingItems: [LibrarySymbolItem] = [
        LibrarySymbolItem(systemImage: "doc.text.fill", title: "讲义", category: .readingWriting, keywords: ["doc", "handout", "text", "notes", "文档", "文章"]),
        LibrarySymbolItem(systemImage: "doc.richtext.fill", title: "论文", category: .readingWriting, keywords: ["pdf", "paper", "richtext", "report", "报告", "期刊"]),
        LibrarySymbolItem(systemImage: "newspaper.fill", title: "报刊", category: .readingWriting, keywords: ["newspaper", "news", "article", "current", "时事", "新闻"]),
        LibrarySymbolItem(systemImage: "magazine.fill", title: "期刊", category: .readingWriting, keywords: ["magazine", "journal", "issue", "阅读", "杂志"]),
        LibrarySymbolItem(systemImage: "pencil.and.outline", title: "笔记", category: .readingWriting, keywords: ["pencil", "note", "write", "draft", "手写", "写作"]),
        LibrarySymbolItem(systemImage: "highlighter", title: "摘录", category: .readingWriting, keywords: ["highlight", "marker", "excerpt", "批注", "荧光笔"]),
        LibrarySymbolItem(systemImage: "note.text", title: "便签", category: .readingWriting, keywords: ["note", "memo", "summary", "速记", "小结"]),
        LibrarySymbolItem(systemImage: "list.bullet.clipboard.fill", title: "提纲", category: .readingWriting, keywords: ["outline", "clipboard", "list", "summary", "大纲", "目录"]),
        LibrarySymbolItem(systemImage: "text.quote", title: "名言", category: .readingWriting, keywords: ["quote", "essay", "citation", "作文", "引用", "素材"]),
        LibrarySymbolItem(systemImage: "doc.append.fill", title: "习题", category: .readingWriting, keywords: ["worksheet", "exercise", "problem", "pages", "练习", "试卷"]),
        LibrarySymbolItem(systemImage: "scroll.fill", title: "古籍", category: .readingWriting, keywords: ["scroll", "classical", "history", "poem", "文言文", "古诗"]),
        LibrarySymbolItem(systemImage: "terminal.fill", title: "脚本", category: .readingWriting, keywords: ["terminal", "shell", "cli", "code", "编程", "命令"]),
        LibrarySymbolItem(systemImage: "chevron.left.forwardslash.chevron.right", title: "代码", category: .readingWriting, keywords: ["code", "programming", "html", "dev", "程序", "开发"]),
        LibrarySymbolItem(systemImage: "mic.fill", title: "听力", category: .readingWriting, keywords: ["audio", "mic", "listening", "speaking", "英语", "口语", "录音"])
    ]

    static let organizationItems: [LibrarySymbolItem] = [
        LibrarySymbolItem(systemImage: "folder.fill", title: "文件夹", category: .organization, keywords: ["folder", "directory", "group", "目录", "分类"]),
        LibrarySymbolItem(systemImage: "tray.full.fill", title: "收件箱", category: .organization, keywords: ["inbox", "tray", "queue", "待整理", "待办"]),
        LibrarySymbolItem(systemImage: "tray.and.arrow.down.fill", title: "归档", category: .organization, keywords: ["archive", "import", "tray", "download", "导入", "收纳"]),
        LibrarySymbolItem(systemImage: "archivebox.fill", title: "资料箱", category: .organization, keywords: ["archive", "box", "storage", "backup", "备份", "仓库"]),
        LibrarySymbolItem(systemImage: "star.fill", title: "重点", category: .organization, keywords: ["star", "favorite", "important", "key", "收藏", "高频"]),
        LibrarySymbolItem(systemImage: "bookmark.fill", title: "错题", category: .organization, keywords: ["bookmark", "wrong", "mistake", "review", "书签", "复盘"]),
        LibrarySymbolItem(systemImage: "flag.fill", title: "优先", category: .organization, keywords: ["flag", "priority", "urgent", "mark", "必看", "标记"]),
        LibrarySymbolItem(systemImage: "pin.fill", title: "置顶", category: .organization, keywords: ["pin", "pinned", "top", "fixed", "固定", "常用"]),
        LibrarySymbolItem(systemImage: "tag.fill", title: "标签", category: .organization, keywords: ["tag", "label", "category", "topic", "主题", "索引"]),
        LibrarySymbolItem(systemImage: "checkmark.seal.fill", title: "已掌握", category: .organization, keywords: ["done", "check", "mastered", "verified", "完成", "通关"]),
        LibrarySymbolItem(systemImage: "exclamationmark.triangle.fill", title: "易错", category: .organization, keywords: ["warning", "alert", "tricky", "mistake", "注意", "陷阱"]),
        LibrarySymbolItem(systemImage: "flame.fill", title: "高频", category: .organization, keywords: ["flame", "hot", "streak", "important", "热点", "必考"]),
        LibrarySymbolItem(systemImage: "trophy.fill", title: "冲刺", category: .organization, keywords: ["trophy", "goal", "award", "win", "竞赛", "满分"]),
        LibrarySymbolItem(systemImage: "target", title: "专项", category: .organization, keywords: ["target", "focus", "drill", "goal", "突破", "专题"])
    ]

    static let timePlanningItems: [LibrarySymbolItem] = [
        LibrarySymbolItem(systemImage: "calendar", title: "日程", category: .timePlanning, keywords: ["calendar", "date", "schedule", "day", "日历", "安排"]),
        LibrarySymbolItem(systemImage: "clock.fill", title: "复盘", category: .timePlanning, keywords: ["clock", "time", "review", "recent", "时间", "回顾"]),
        LibrarySymbolItem(systemImage: "timer", title: "模考", category: .timePlanning, keywords: ["timer", "countdown", "exam", "timed", "计时", "模拟"]),
        LibrarySymbolItem(systemImage: "hourglass", title: "倒计时", category: .timePlanning, keywords: ["hourglass", "deadline", "wait", "ddl", "截止", "沙漏"]),
        LibrarySymbolItem(systemImage: "bell.fill", title: "提醒", category: .timePlanning, keywords: ["bell", "alarm", "remind", "alert", "闹钟", "通知"]),
        LibrarySymbolItem(systemImage: "checklist", title: "清单", category: .timePlanning, keywords: ["checklist", "todo", "task", "tasks", "任务", "待办"]),
        LibrarySymbolItem(systemImage: "repeat", title: "间隔复习", category: .timePlanning, keywords: ["repeat", "spaced", "cycle", "anki", "循环", "记忆"]),
        LibrarySymbolItem(systemImage: "arrow.triangle.2.circlepath", title: "迭代", category: .timePlanning, keywords: ["sync", "refresh", "cycle", "update", "同步", "更新"]),
        LibrarySymbolItem(systemImage: "calendar.badge.clock", title: "规划", category: .timePlanning, keywords: ["plan", "schedule", "timeline", "calendar", "计划表", "周计划"]),
        LibrarySymbolItem(systemImage: "flag.checkered", title: "里程碑", category: .timePlanning, keywords: ["milestone", "finish", "goal", "sprint", "终点", "阶段"])
    ]

    static let generalItems: [LibrarySymbolItem] = [
        LibrarySymbolItem(systemImage: "lightbulb.fill", title: "灵感", category: .general, keywords: ["idea", "bulb", "tip", "insight", "思路", "启发"]),
        LibrarySymbolItem(systemImage: "sparkles", title: "精选", category: .general, keywords: ["sparkle", "featured", "best", "magic", "高亮", "推荐"]),
        LibrarySymbolItem(systemImage: "heart.fill", title: "喜爱", category: .general, keywords: ["heart", "love", "like", "favorite", "喜欢", "收藏"]),
        LibrarySymbolItem(systemImage: "bolt.circle.fill", title: "速查", category: .general, keywords: ["fast", "quick", "cheatsheet", "bolt", "手册", "卡片"]),
        LibrarySymbolItem(systemImage: "magnifyingglass", title: "探究", category: .general, keywords: ["search", "research", "explore", "find", "研究", "查证"]),
        LibrarySymbolItem(systemImage: "link", title: "关联", category: .general, keywords: ["link", "url", "reference", "connect", "链接", "参考"]),
        LibrarySymbolItem(systemImage: "paperclip", title: "附件", category: .general, keywords: ["attach", "paperclip", "file", "supplement", "补充", "材料"]),
        LibrarySymbolItem(systemImage: "puzzlepiece.fill", title: "专题", category: .general, keywords: ["puzzle", "module", "topic", "unit", "模块", "综合"]),
        LibrarySymbolItem(systemImage: "cube.fill", title: "模型", category: .general, keywords: ["cube", "3d", "model", "solid", "立体", "结构"]),
        LibrarySymbolItem(systemImage: "compass.drawing", title: "制图", category: .general, keywords: ["compass", "drawing", "draft", "geometry", "圆规", "作图"]),
        LibrarySymbolItem(systemImage: "camera.fill", title: "拍照", category: .general, keywords: ["camera", "scan", "photo", "capture", "扫描", "拍题"]),
        LibrarySymbolItem(systemImage: "photo.fill", title: "图集", category: .general, keywords: ["photo", "image", "picture", "gallery", "图片", "相册"]),
        LibrarySymbolItem(systemImage: "cloud.fill", title: "云端", category: .general, keywords: ["cloud", "drive", "sync", "backup", "网盘", "云同步"]),
        LibrarySymbolItem(systemImage: "lock.fill", title: "私密", category: .general, keywords: ["lock", "private", "secret", "safe", "加密", "重要"])
    ]

    static let allItems: [LibrarySymbolItem] =
        subjectsItems
        + scienceMathItems
        + readingWritingItems
        + organizationItems
        + timePlanningItems
        + generalItems

    static let itemsByCategory: [LibraryIconCategory: [LibrarySymbolItem]] = [
        .subjects: subjectsItems,
        .scienceMath: scienceMathItems,
        .readingWriting: readingWritingItems,
        .organization: organizationItems,
        .timePlanning: timePlanningItems,
        .general: generalItems
    ]

    static let itemIndex: [String: LibrarySymbolItem] = {
        var map: [String: LibrarySymbolItem] = [:]
        map.reserveCapacity(allItems.count)
        for item in allItems {
            map[item.systemImage] = item
        }
        return map
    }()

    static func items(in category: LibraryIconCategory?) -> [LibrarySymbolItem] {
        guard let category else { return allItems }
        return itemsByCategory[category] ?? []
    }

    static func item(forSystemImage symbolName: String) -> LibrarySymbolItem? {
        let trimmed = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return itemIndex[trimmed]
    }

    static func search(query: String, category: LibraryIconCategory? = nil) -> [LibrarySymbolItem] {
        let source = items(in: category)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return source }
        return source.filter { $0.matches(query: trimmed) }
    }

    static func isSymbolAvailable(_ symbolName: String) -> Bool {
        let trimmed = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        #if canImport(UIKit)
        return UIImage(systemName: trimmed) != nil
        #else
        return true
        #endif
    }

    static func resolvedSymbol(_ preferred: String?, fallback: String) -> String {
        if let preferred {
            let trimmed = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && isSymbolAvailable(trimmed) {
                return trimmed
            }
        }
        let cleanFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanFallback.isEmpty && isSymbolAvailable(cleanFallback) {
            return cleanFallback
        }
        return "doc.fill"
    }
}
