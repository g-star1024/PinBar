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

enum HomeSiteCatalog {
    /// 首页站点按“同一网站”显示收藏态：忽略 http/https、路径、query、fragment 和 www。
    /// 仅用于状态展示，不改变书签按具体 URL 去重和打开的行为。
    static func contains(_ url: URL, bookmarks: [Bookmark]) -> Bool {
        guard let host = normalizedHost(url) else { return false }
        if bookmarks.contains(where: { normalizedHost(URL(string: $0.url)) == host }) {
            return true
        }
        return SiteNav.categories.contains { category in
            category.sites.contains { normalizedHost(URL(string: $0.url)) == host }
        }
    }

    private static func normalizedHost(_ url: URL?) -> String? {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

enum SiteNav {

    static let categories: [NavCategory] = [
        NavCategory(id: "featured", titleKey: "nav.featured", symbol: "star", sites: [
            NavSite(title: "ChatGPT", url: "https://chat.openai.com/"),
            NavSite(title: "Twitter", url: "https://twitter.com/"),
            NavSite(title: "Weibo", url: "https://www.weibo.com/"),
            NavSite(title: "小红书", url: "https://www.xiaohongshu.com/explore"),
            NavSite(title: "Instagram", url: "https://www.instagram.com/"),
            NavSite(title: "DeepL", url: "https://www.deepl.com/"),
            NavSite(title: "Weather", url: "https://www.weather.com/"),
            NavSite(title: "Translate", url: "https://translate.google.com/"),
            NavSite(title: "Calendar", url: "https://calendar.google.com/"),
            NavSite(title: "Notion", url: "https://www.notion.com/"),
            NavSite(title: "Baidu", url: "https://www.baidu.com/"),
            NavSite(title: "Stock", url: "https://finance.yahoo.com/"),
            NavSite(title: "Telegram", url: "https://web.telegram.org/z/"),
            NavSite(title: "WeChat", url: "https://web1.wechat.com/"),
            NavSite(title: "微信文件传输助手", url: "https://szfilehelper.weixin.qq.com/"),
            NavSite(title: "Line", url: "https://web-login-test.herokuapp.com/"),
            NavSite(title: "TMP Link", url: "https://tmp.link/?s=mx"),
            NavSite(title: "Naver", url: "https://www.naver.com/"),
            NavSite(title: "Gmail", url: "https://mail.google.com/"),
            NavSite(title: "Coinbase", url: "https://www.coinbase.com/price"),
            NavSite(title: "Coinranking", url: "https://coinranking.com/"),
            NavSite(title: "今日头条", url: "https://m.toutiao.com/"),
            NavSite(title: "QQ邮箱", url: "https://mail.qq.com/"),
            NavSite(title: "百度网盘", url: "https://pan.baidu.com/"),
            NavSite(title: "WPS办公", url: "https://www.kdocs.cn/"),
            NavSite(title: "ヤフオク", url: "https://auctions.yahoo.co.jp"),
            NavSite(title: "メルカリ", url: "https://jp.mercari.com"),
            NavSite(title: "Google", url: "https://www.google.com"),
            NavSite(title: "GitHub", url: "https://github.com"),
            NavSite(title: "YouTube", url: "https://www.youtube.com"),
            NavSite(title: "哔哩哔哩", url: "https://www.bilibili.com"),
            NavSite(title: "知乎", url: "https://www.zhihu.com")
        ]),
        NavCategory(id: "search", titleKey: "nav.search", symbol: "magnifyingglass", sites: [
            NavSite(title: "Google", url: "https://www.google.com"),
            NavSite(title: "Bing", url: "https://www.bing.com"),
            NavSite(title: "DuckDuckGo", url: "https://duckduckgo.com"),
            NavSite(title: "百度", url: "https://www.baidu.com"),
            NavSite(title: "搜狗", url: "https://www.sogou.com"),
            NavSite(title: "360搜索", url: "https://www.so.com")
        ]),
        NavCategory(id: "ai", titleKey: "nav.ai", symbol: "sparkles", sites: [
            NavSite(title: "ChatGPT", url: "https://chatgpt.com"),
            NavSite(title: "Claude", url: "https://claude.ai"),
            NavSite(title: "Gemini", url: "https://gemini.google.com"),
            NavSite(title: "Copilot", url: "https://copilot.microsoft.com"),
            NavSite(title: "Perplexity", url: "https://www.perplexity.ai"),
            NavSite(title: "通义千问", url: "https://tongyi.aliyun.com"),
            NavSite(title: "文心一言", url: "https://yiyan.baidu.com"),
            NavSite(title: "豆包", url: "https://www.doubao.com"),
            NavSite(title: "Kimi", url: "https://kimi.moonshot.cn")
        ]),
        NavCategory(id: "ai-image", titleKey: "nav.aiImage", symbol: "photo", sites: [
            NavSite(title: "即梦 AI", url: "https://jimeng.jianying.com/"),
            NavSite(title: "通义万相", url: "https://tongyi.aliyun.com/wanxiang/"),
            NavSite(title: "文心一格", url: "https://yige.baidu.com/"),
            NavSite(title: "LiblibAI", url: "https://www.liblib.art/"),
            NavSite(title: "SeaArt", url: "https://www.seaart.ai/"),
            NavSite(title: "Tensor.Art", url: "https://tensor.art/"),
            NavSite(title: "Civitai", url: "https://civitai.com/"),
            NavSite(title: "Leonardo", url: "https://leonardo.ai/"),
            NavSite(title: "Ideogram", url: "https://ideogram.ai/"),
            NavSite(title: "Recraft", url: "https://www.recraft.ai/"),
            NavSite(title: "Krea", url: "https://www.krea.ai/"),
            NavSite(title: "Firefly", url: "https://firefly.adobe.com/"),
            NavSite(title: "Midjourney", url: "https://www.midjourney.com/"),
            NavSite(title: "Stable Diffusion", url: "https://stablediffusionweb.com/"),
            NavSite(title: "Canva AI", url: "https://www.canva.com/ai-image-generator/")
        ]),
        NavCategory(id: "ai-video", titleKey: "nav.aiVideo", symbol: "video", sites: [
            NavSite(title: "可灵 AI", url: "https://klingai.com/"),
            NavSite(title: "即梦视频", url: "https://jimeng.jianying.com/ai-tool/video/generate"),
            NavSite(title: "Vidu", url: "https://www.vidu.com/"),
            NavSite(title: "海螺 AI", url: "https://hailuoai.video/"),
            NavSite(title: "PixVerse", url: "https://pixverse.ai/"),
            NavSite(title: "Runway", url: "https://runwayml.com/"),
            NavSite(title: "Pika", url: "https://pika.art/"),
            NavSite(title: "Luma Dream Machine", url: "https://lumalabs.ai/dream-machine"),
            NavSite(title: "Genmo", url: "https://www.genmo.ai/"),
            NavSite(title: "Sora", url: "https://sora.com/"),
            NavSite(title: "HeyGen", url: "https://www.heygen.com/"),
            NavSite(title: "Synthesia", url: "https://www.synthesia.io/"),
            NavSite(title: "Kaiber", url: "https://kaiber.ai/")
        ]),
        NavCategory(id: "social", titleKey: "nav.social", symbol: "bubble.left.and.bubble.right", sites: [
            NavSite(title: "Twitter", url: "https://twitter.com/"),
            NavSite(title: "Weibo", url: "https://www.weibo.com/"),
            NavSite(title: "Instagram", url: "https://www.instagram.com/"),
            NavSite(title: "Telegram", url: "https://web.telegram.org/z/"),
            NavSite(title: "Facebook", url: "https://www.facebook.com/"),
            NavSite(title: "Messenger", url: "https://www.messenger.com/"),
            NavSite(title: "即刻", url: "https://web.okjike.com/login"),
            NavSite(title: "WeChat", url: "https://web.wechat.com/"),
            NavSite(title: "微信文件传输助手", url: "https://szfilehelper.weixin.qq.com/"),
            NavSite(title: "小红书", url: "https://www.xiaohongshu.com/explore"),
            NavSite(title: "Douban", url: "https://www.douban.com/"),
            NavSite(title: "Line", url: "https://web-login-test.herokuapp.com/"),
            NavSite(title: "WhatsApp", url: "https://web.whatsapp.com/"),
            NavSite(title: "Snapchat", url: "https://accounts.snapchat.com/accounts/login?client_id=geo"),
            NavSite(title: "Discord", url: "https://discord.com/app"),
            NavSite(title: "Github", url: "https://www.github.com/"),
            NavSite(title: "LinkedIn", url: "https://www.linkedin.com/"),
            NavSite(title: "Pinterest", url: "https://www.pinterest.com/"),
            NavSite(title: "Quora", url: "https://www.quora.com/"),
            NavSite(title: "MSN", url: "https://www.msn.com/"),
            NavSite(title: "Roblox", url: "https://www.roblox.com/"),
            NavSite(title: "Reddit", url: "https://www.reddit.com/"),
            NavSite(title: "知乎", url: "https://www.zhihu.com")
        ]),
        NavCategory(id: "media", titleKey: "nav.media", symbol: "play.rectangle", sites: [
            NavSite(title: "YouTube", url: "https://www.youtube.com/"),
            NavSite(title: "抖音", url: "https://www.douyin.com/discover"),
            NavSite(title: "网易云音乐", url: "https://y.music.163.com/m"),
            NavSite(title: "QQ音乐", url: "https://y.qq.com/"),
            NavSite(title: "Lofi Cafe", url: "https://www.lofi.cafe/"),
            NavSite(title: "腾讯视频", url: "https://m.v.qq.com/"),
            NavSite(title: "爱奇艺", url: "https://m.iqiyi.com/"),
            NavSite(title: "哔哩哔哩", url: "https://www.bilibili.com/"),
            NavSite(title: "TikTok", url: "https://www.tiktok.com/"),
            NavSite(title: "Music", url: "https://music.youtube.com/"),
            NavSite(title: "Spotify", url: "https://open.spotify.com/"),
            NavSite(title: "Line Music", url: "https://music.line.me/webapp"),
            NavSite(title: "Netflix", url: "https://netflix.com/"),
            NavSite(title: "HBO", url: "https://www.hbo.com/"),
            NavSite(title: "Sound Cloud", url: "https://m.soundcloud.com/"),
            NavSite(title: "Janjo", url: "https://www.jango.com/"),
            NavSite(title: "Last FM", url: "https://www.last.fm/"),
            NavSite(title: "Vimeo", url: "https://vimeo.com/watch"),
            NavSite(title: "Twitch", url: "https://www.twitch.tv/"),
            NavSite(title: "喜马拉雅", url: "https://www.ximalaya.com/"),
            NavSite(title: "企鹅电台", url: "https://fm.qq.com/"),
            NavSite(title: "优酷", url: "https://www.youku.com"),
            NavSite(title: "Apple Music", url: "https://music.apple.com"),
            NavSite(title: "酷狗", url: "https://www.kugou.com")
        ]),
        NavCategory(id: "productivity", titleKey: "nav.productivity", symbol: "briefcase", sites: [
            NavSite(title: "ChatGPT", url: "https://chat.openai.com/"),
            NavSite(title: "Gmail", url: "https://mail.google.com/"),
            NavSite(title: "Baidu", url: "https://www.baidu.com/"),
            NavSite(title: "Stock", url: "https://finance.yahoo.com/"),
            NavSite(title: "Naver", url: "https://www.naver.com/"),
            NavSite(title: "Coinbase", url: "https://www.coinbase.com/price"),
            NavSite(title: "Coinranking", url: "https://coinranking.com/"),
            NavSite(title: "WPS办公", url: "https://www.kdocs.cn/"),
            NavSite(title: "Google Drive", url: "https://drive.google.com/"),
            NavSite(title: "Google Map", url: "https://www.google.com/maps"),
            NavSite(title: "Microsoft Teams", url: "https://www.microsoft.com/microsoft-teams/log-in"),
            NavSite(title: "Grammarly", url: "https://app.grammarly.com/"),
            NavSite(title: "Dropbox", url: "https://dropbox.com/"),
            NavSite(title: "股票", url: "https://wap.eastmoney.com/"),
            NavSite(title: "Google Keep", url: "https://keep.google.com/"),
            NavSite(title: "Trello", url: "https://trello.com/"),
            NavSite(title: "TickTick", url: "https://ticktick.com/"),
            NavSite(title: "Binance", url: "https://www.binance.com/en/markets"),
            NavSite(title: "OneDrive", url: "https://onedrive.live.com/"),
            NavSite(title: "Amazon", url: "https://www.amazon.com/"),
            NavSite(title: "京东", url: "https://www.jd.com/"),
            NavSite(title: "腾讯文档", url: "https://docs.qq.com/"),
            NavSite(title: "百度地图", url: "https://map.baidu.com/mobile/webapp/index/index/"),
            NavSite(title: "腾讯会议", url: "https://meeting.tencent.com/"),
            NavSite(title: "AI思维导图", url: "https://shutu.cn/?from=mx"),
            NavSite(title: "免费AI写作", url: "https://ibiling.cn/?from=mx")
        ]),
        NavCategory(id: "read", titleKey: "nav.read", symbol: "newspaper", sites: [
            NavSite(title: "今日头条", url: "https://m.toutiao.com/?W2atIF=1"),
            NavSite(title: "网易新闻", url: "https://163.com/"),
            NavSite(title: "腾讯新闻", url: "https://qq.com/"),
            NavSite(title: "新浪新闻", url: "https://sina.cn"),
            NavSite(title: "Kindle", url: "https://read.amazon.com"),
            NavSite(title: "微信读书", url: "https://weread.qq.com/"),
            NavSite(title: "番茄小说", url: "https://fanqienovel.com/"),
            NavSite(title: "36氪", url: "https://36kr.com/"),
            NavSite(title: "腾讯动漫", url: "https://ac.qq.com/"),
            NavSite(title: "Bilibili漫画", url: "https://manga.bilibili.com/"),
            NavSite(title: "起点中文", url: "https://m.qidian.com/"),
            NavSite(title: "New York Times", url: "https://www.nytimes.com/"),
            NavSite(title: "Wall Street Journal", url: "https://www.wsj.com/"),
            NavSite(title: "CNN", url: "https://cnn.com/"),
            NavSite(title: "ヤフーニュース", url: "https://news.yahoo.co.jp"),
            NavSite(title: "NewsPicks", url: "https://newspicks.com"),
            NavSite(title: "National Geographic", url: "https://www.nationalgeographic.com/"),
            NavSite(title: "Fox News", url: "https://www.foxnews.com/"),
            NavSite(title: "AOL", url: "https://www.aol.com/"),
            NavSite(title: "Google News", url: "https://news.google.com"),
            NavSite(title: "NPR", url: "https://www.npr.org/"),
            NavSite(title: "澎湃", url: "https://thepaper.cn/"),
            NavSite(title: "雪球", url: "https://xueqiu.com/"),
            NavSite(title: "新浪财经", url: "https://finance.sina.cn/"),
            NavSite(title: "Hacker News", url: "https://news.ycombinator.com"),
            NavSite(title: "虎嗅", url: "https://www.huxiu.com"),
            NavSite(title: "少数派", url: "https://sspai.com"),
            NavSite(title: "BBC", url: "https://www.bbc.com"),
            NavSite(title: "The Verge", url: "https://www.theverge.com"),
            NavSite(title: "知乎日报", url: "https://daily.zhihu.com")
        ]),
        NavCategory(id: "games", titleKey: "nav.games", symbol: "gamecontroller", sites: [
            NavSite(title: "2048", url: "https://2048.menubarx.app/"),
            NavSite(title: "Wordle", url: "https://www.nytimes.com/games/wordle/"),
            NavSite(title: "Flappy Bird", url: "https://flappybird.io/"),
            NavSite(title: "Sudoku", url: "https://sudoku.game/"),
            NavSite(title: "欢乐斗地主", url: "https://gamer.qq.com/v2/cloudgame/game/95179"),
            NavSite(title: "T-Rex Dinosaur", url: "https://wayou.github.io/t-rex-runner/"),
            NavSite(title: "Solitaire", url: "https://online-solitaire.com/"),
            NavSite(title: "Chess", url: "https://www.chess.com/"),
            NavSite(title: "Go", url: "https://m.19x19.com/engine/index"),
            NavSite(title: "Retro Games", url: "https://emulatorgames.online/"),
            NavSite(title: "FC游戏合集", url: "https://lab.mkblog.cn/FCGames/#/"),
            NavSite(title: "Infinity Games", url: "https://games.infinitynewtab.com/"),
            NavSite(title: "PlayClassic", url: "https://playclassic.games/"),
            NavSite(title: "Poki Games", url: "https://poki.com/"),
            NavSite(title: "Gamaverse", url: "https://gamaverse.com/"),
            NavSite(title: "slither.io", url: "https://slither.io/"),
            NavSite(title: "Crazy Games", url: "https://www.crazygames.com/"),
            NavSite(title: "Red Alert 2", url: "https://game.chronodivide.com/"),
            NavSite(title: "Bomb Hopper", url: "https://bombhopper.io/"),
            NavSite(title: "Tetra", url: "https://tmaiadev-tetra.netlify.app/"),
            NavSite(title: "Pacman", url: "https://bobrov.dev/pacman-pwa/index.html"),
            NavSite(title: "BreakLock", url: "https://maxwellito.github.io/breaklock/"),
            NavSite(title: "Snake", url: "https://snake-pwa.github.io/"),
            NavSite(title: "The Circle", url: "https://the-circle.app/"),
            NavSite(title: "Tic Tac Toe", url: "https://tmaiadev-tictactoe.netlify.app/"),
            NavSite(title: "koolsol", url: "https://www.koolsol.com/"),
            NavSite(title: "Finding Nora", url: "https://nora.netlify.app/"),
            NavSite(title: "Sudoku Simple", url: "https://sudoku.jull.dev/"),
            NavSite(title: "Tower Swap", url: "https://www.crazygames.com/game/tower-swap"),
            NavSite(title: "The Cube", url: "https://www.gamepix.com/play/sweet-mania-full"),
            NavSite(title: "Klondike Solitaire", url: "https://solitaired.com/klondike-solitaire")
        ]),
        NavCategory(id: "shopping", titleKey: "nav.shopping", symbol: "cart", sites: [
            NavSite(title: "淘宝", url: "https://www.taobao.com"),
            NavSite(title: "京东", url: "https://www.jd.com"),
            NavSite(title: "拼多多", url: "https://www.pinduoduo.com"),
            NavSite(title: "天猫", url: "https://www.tmall.com"),
            NavSite(title: "亚马逊", url: "https://www.amazon.com"),
            NavSite(title: "1688", url: "https://www.1688.com"),
            NavSite(title: "闲鱼", url: "https://www.goofish.com")
        ]),
        NavCategory(id: "dev", titleKey: "nav.dev", symbol: "chevron.left.forwardslash.chevron.right", sites: [
            NavSite(title: "GitHub", url: "https://github.com"),
            NavSite(title: "Stack Overflow", url: "https://stackoverflow.com"),
            NavSite(title: "MDN", url: "https://developer.mozilla.org"),
            NavSite(title: "npm", url: "https://www.npmjs.com"),
            NavSite(title: "Docker", url: "https://www.docker.com"),
            NavSite(title: "VS Code", url: "https://code.visualstudio.com"),
            NavSite(title: "GitLab", url: "https://gitlab.com"),
            NavSite(title: "Gitee", url: "https://gitee.com"),
            NavSite(title: "JetBrains", url: "https://www.jetbrains.com")
        ]),
        NavCategory(id: "design", titleKey: "nav.design", symbol: "paintbrush", sites: [
            NavSite(title: "Figma", url: "https://www.figma.com"),
            NavSite(title: "Dribbble", url: "https://dribbble.com"),
            NavSite(title: "Behance", url: "https://www.behance.net"),
            NavSite(title: "花瓣", url: "https://huaban.com"),
            NavSite(title: "Pinterest", url: "https://www.pinterest.com"),
            NavSite(title: "Unsplash", url: "https://unsplash.com"),
            NavSite(title: "Iconfont", url: "https://www.iconfont.cn")
        ]),
        NavCategory(id: "tools", titleKey: "nav.tools", symbol: "wrench.and.screwdriver", sites: [
            NavSite(title: "Weather", url: "https://www.weather.com/"),
            NavSite(title: "Calendar", url: "https://calendar.google.com/"),
            NavSite(title: "Notion", url: "https://www.notion.com/"),
            NavSite(title: "TMP Link", url: "https://ttttt.link"),
            NavSite(title: "TMP Link", url: "https://app.tmp.link/"),
            NavSite(title: "QQ邮箱", url: "https://mail.qq.com/"),
            NavSite(title: "百度网盘", url: "https://pan.baidu.com/"),
            NavSite(title: "ヤフオク", url: "https://auctions.yahoo.co.jp"),
            NavSite(title: "メルカリ", url: "https://jp.mercari.com"),
            NavSite(title: "Duolingo", url: "https://www.duolingo.com/"),
            NavSite(title: "Calculator", url: "https://www.theonlinecalculator.com/"),
            NavSite(title: "World Time", url: "https://time.is/"),
            NavSite(title: "Holiday", url: "https://www.wincalendar.com/Holiday-Calendar/May-2022"),
            NavSite(title: "Currency Calc", url: "https://www.currency-calc.com/"),
            NavSite(title: "Tomato Timer", url: "https://tomatotimer.app/"),
            NavSite(title: "Redax Sounds", url: "https://redaxsounds.netlify.app/"),
            NavSite(title: "QRcode", url: "https://www.qrcode-monkey.com/"),
            NavSite(title: "Compress Image", url: "https://compressimage.io/"),
            NavSite(title: "Notepad", url: "https://notepad.js.org/"),
            NavSite(title: "SpeedTest", url: "https://www.speedtest.net/"),
            NavSite(title: "My IP", url: "https://www.myip.com/"),
            NavSite(title: "Flip Clock", url: "https://flipclock.us/"),
            NavSite(title: "Pomofocus", url: "https://pomofocus.io/"),
            NavSite(title: "Nwote", url: "https://nwote.netlify.app/"),
            NavSite(title: "DeepL", url: "https://www.deepl.com/"),
            NavSite(title: "Translate", url: "https://translate.google.com/"),
            NavSite(title: "Wallpaper", url: "https://www.pexels.com/search/wallpaper/"),
            NavSite(title: "OCR", url: "https://convertio.co/ocr/"),
            NavSite(title: "Figma", url: "https://www.figma.com/"),
            NavSite(title: "Color Hunt", url: "https://colorhunt.co/"),
            NavSite(title: "万年历", url: "https://wannianrili.bmcx.com/"),
            NavSite(title: "Body BMI", url: "https://www-jvktpeglfs.now.sh/"),
            NavSite(title: "Gmail", url: "https://mail.google.com"),
            NavSite(title: "飞书", url: "https://www.feishu.cn"),
            NavSite(title: "有道翻译", url: "https://fanyi.youdao.com"),
            NavSite(title: "快递100", url: "https://www.kuaidi100.com"),
            NavSite(title: "中国天气", url: "https://www.weather.com.cn")
        ]),
        NavCategory(id: "learn", titleKey: "nav.learn", symbol: "book", sites: [
            NavSite(title: "维基百科", url: "https://zh.wikipedia.org"),
            NavSite(title: "Coursera", url: "https://www.coursera.org"),
            NavSite(title: "可汗学院", url: "https://www.khanacademy.org"),
            NavSite(title: "中国大学MOOC", url: "https://www.icourse163.org"),
            NavSite(title: "Quora", url: "https://www.quora.com")
        ]),
        NavCategory(id: "other", titleKey: "nav.other", symbol: "ellipsis.circle", sites: [
            NavSite(title: "Gold Fishies", url: "https://goldfishies.com/"),
            NavSite(title: "Pet Penguins", url: "https://petpenguins.com"),
            NavSite(title: "Hammy Home", url: "https://hammyhome.com"),
            NavSite(title: "Spider", url: "https://cdn.abowman.com/widgets/spider/spider.html"),
            NavSite(title: "turtles", url: "https://cdn.abowman.com/widgets/turtles/")
        ])
    ]
}
