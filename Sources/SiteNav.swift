import Foundation

/// 首页内置网站导航目录（v0.3.0）：按功能分类的常用站点，标题 + URL，
/// 对标 MenubarX 主页图标墙与主流导航站。站点名为品牌原名（不参与本地化）。
/// 自定义站点（用户书签）由 BookmarkManager 提供，在 HomeGridView 中置顶展示。

struct NavSite {
    let title: String
    let url: String
}

struct NavCategory {
    let id: String
    /// 分类标题本地化 key
    let titleKey: String
    let symbol: String
    let sites: [NavSite]
}

enum SiteNav {

    static let categories: [NavCategory] = [
        NavCategory(id: "common", titleKey: "nav.common", symbol: "star", sites: [
            NavSite(title: "Google",    url: "https://www.google.com"),
            NavSite(title: "GitHub",    url: "https://github.com"),
            NavSite(title: "YouTube",   url: "https://www.youtube.com"),
            NavSite(title: "ChatGPT",   url: "https://chatgpt.com"),
            NavSite(title: "Gmail",     url: "https://mail.google.com"),
            NavSite(title: "百度",       url: "https://www.baidu.com"),
            NavSite(title: "哔哩哔哩",    url: "https://www.bilibili.com"),
            NavSite(title: "知乎",       url: "https://www.zhihu.com")
        ]),
        NavCategory(id: "search", titleKey: "nav.search", symbol: "magnifyingglass", sites: [
            NavSite(title: "Google",     url: "https://www.google.com"),
            NavSite(title: "Bing",       url: "https://www.bing.com"),
            NavSite(title: "DuckDuckGo", url: "https://duckduckgo.com"),
            NavSite(title: "百度",        url: "https://www.baidu.com"),
            NavSite(title: "搜狗",        url: "https://www.sogou.com"),
            NavSite(title: "360搜索",     url: "https://www.so.com")
        ]),
        NavCategory(id: "ai", titleKey: "nav.ai", symbol: "sparkles", sites: [
            NavSite(title: "ChatGPT",      url: "https://chatgpt.com"),
            NavSite(title: "Claude",       url: "https://claude.ai"),
            NavSite(title: "Gemini",       url: "https://gemini.google.com"),
            NavSite(title: "Copilot",      url: "https://copilot.microsoft.com"),
            NavSite(title: "Perplexity",   url: "https://www.perplexity.ai"),
            NavSite(title: "通义千问",      url: "https://tongyi.aliyun.com"),
            NavSite(title: "文心一言",      url: "https://yiyan.baidu.com"),
            NavSite(title: "豆包",         url: "https://www.doubao.com"),
            NavSite(title: "Kimi",         url: "https://kimi.moonshot.cn")
        ]),
        NavCategory(id: "social", titleKey: "nav.social", symbol: "bubble.left.and.bubble.right", sites: [
            NavSite(title: "X",          url: "https://x.com"),
            NavSite(title: "微博",        url: "https://weibo.com"),
            NavSite(title: "知乎",        url: "https://www.zhihu.com"),
            NavSite(title: "小红书",      url: "https://www.xiaohongshu.com"),
            NavSite(title: "Reddit",     url: "https://www.reddit.com"),
            NavSite(title: "Telegram",   url: "https://web.telegram.org"),
            NavSite(title: "Discord",    url: "https://discord.com"),
            NavSite(title: "Facebook",   url: "https://www.facebook.com"),
            NavSite(title: "Instagram",  url: "https://www.instagram.com")
        ]),
        NavCategory(id: "video", titleKey: "nav.video", symbol: "play.rectangle", sites: [
            NavSite(title: "YouTube",    url: "https://www.youtube.com"),
            NavSite(title: "哔哩哔哩",    url: "https://www.bilibili.com"),
            NavSite(title: "抖音",        url: "https://www.douyin.com"),
            NavSite(title: "爱奇艺",      url: "https://www.iqiyi.com"),
            NavSite(title: "腾讯视频",    url: "https://v.qq.com"),
            NavSite(title: "优酷",        url: "https://www.youku.com"),
            NavSite(title: "Netflix",    url: "https://www.netflix.com"),
            NavSite(title: "Twitch",     url: "https://www.twitch.tv")
        ]),
        NavCategory(id: "music", titleKey: "nav.music", symbol: "music.note", sites: [
            NavSite(title: "网易云音乐", url: "https://music.163.com"),
            NavSite(title: "QQ音乐",     url: "https://y.qq.com"),
            NavSite(title: "Spotify",   url: "https://open.spotify.com"),
            NavSite(title: "Apple Music", url: "https://music.apple.com"),
            NavSite(title: "酷狗",      url: "https://www.kugou.com")
        ]),
        NavCategory(id: "shopping", titleKey: "nav.shopping", symbol: "cart", sites: [
            NavSite(title: "淘宝",     url: "https://www.taobao.com"),
            NavSite(title: "京东",     url: "https://www.jd.com"),
            NavSite(title: "拼多多",   url: "https://www.pinduoduo.com"),
            NavSite(title: "天猫",     url: "https://www.tmall.com"),
            NavSite(title: "亚马逊",   url: "https://www.amazon.com"),
            NavSite(title: "1688",    url: "https://www.1688.com"),
            NavSite(title: "闲鱼",     url: "https://www.goofish.com")
        ]),
        NavCategory(id: "news", titleKey: "nav.news", symbol: "newspaper", sites: [
            NavSite(title: "Hacker News", url: "https://news.ycombinator.com"),
            NavSite(title: "36氪",        url: "https://36kr.com"),
            NavSite(title: "虎嗅",        url: "https://www.huxiu.com"),
            NavSite(title: "少数派",      url: "https://sspai.com"),
            NavSite(title: "今日头条",    url: "https://www.toutiao.com"),
            NavSite(title: "BBC",        url: "https://www.bbc.com"),
            NavSite(title: "The Verge",  url: "https://www.theverge.com"),
            NavSite(title: "知乎日报",    url: "https://daily.zhihu.com")
        ]),
        NavCategory(id: "dev", titleKey: "nav.dev", symbol: "chevron.left.forwardslash.chevron.right", sites: [
            NavSite(title: "GitHub",          url: "https://github.com"),
            NavSite(title: "Stack Overflow",  url: "https://stackoverflow.com"),
            NavSite(title: "MDN",             url: "https://developer.mozilla.org"),
            NavSite(title: "npm",             url: "https://www.npmjs.com"),
            NavSite(title: "Docker",          url: "https://www.docker.com"),
            NavSite(title: "VS Code",         url: "https://code.visualstudio.com"),
            NavSite(title: "GitLab",          url: "https://gitlab.com"),
            NavSite(title: "Gitee",           url: "https://gitee.com"),
            NavSite(title: "JetBrains",       url: "https://www.jetbrains.com")
        ]),
        NavCategory(id: "design", titleKey: "nav.design", symbol: "paintbrush", sites: [
            NavSite(title: "Figma",     url: "https://www.figma.com"),
            NavSite(title: "Dribbble",  url: "https://dribbble.com"),
            NavSite(title: "Behance",   url: "https://www.behance.net"),
            NavSite(title: "花瓣",      url: "https://huaban.com"),
            NavSite(title: "Pinterest", url: "https://www.pinterest.com"),
            NavSite(title: "Unsplash",  url: "https://unsplash.com"),
            NavSite(title: "Iconfont",  url: "https://www.iconfont.cn")
        ]),
        NavCategory(id: "tools", titleKey: "nav.tools", symbol: "wrench.and.screwdriver", sites: [
            NavSite(title: "Gmail",       url: "https://mail.google.com"),
            NavSite(title: "Notion",      url: "https://www.notion.so"),
            NavSite(title: "飞书",        url: "https://www.feishu.cn"),
            NavSite(title: "有道翻译",    url: "https://fanyi.youdao.com"),
            NavSite(title: "快递100",     url: "https://www.kuaidi100.com"),
            NavSite(title: "中国天气",    url: "https://www.weather.com.cn"),
            NavSite(title: "百度网盘",    url: "https://pan.baidu.com")
        ]),
        NavCategory(id: "learn", titleKey: "nav.learn", symbol: "book", sites: [
            NavSite(title: "维基百科",     url: "https://zh.wikipedia.org"),
            NavSite(title: "Coursera",    url: "https://www.coursera.org"),
            NavSite(title: "可汗学院",     url: "https://www.khanacademy.org"),
            NavSite(title: "中国大学MOOC", url: "https://www.icourse163.org"),
            NavSite(title: "Quora",       url: "https://www.quora.com")
        ])
    ]
}
