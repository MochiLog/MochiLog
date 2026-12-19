#!/usr/bin/env swift  // Render localized App Store artwork around unmodified simulator screenshots.
import AppKit
import Foundation
import ImageIO

struct Message {
  let headline: String
  let detail: String
  let category: String
}

let copy: [String: [String: [Message]]] = [
  "ja": [
    "iphone": [
      .init(
        headline: "電池の状態を、\nひと目で。", detail: "iPhoneもApple Watchも、毎日の記録をすっきり確認。", category: "ホーム"),
      .init(headline: "数字の裏側まで、\nちゃんと見える。", detail: "容量・充放電回数・診断結果を一画面に。", category: "ログ詳細"),
      .init(headline: "変化が見えると、\n安心できる。", detail: "容量とサイクルの推移をグラフで追跡。", category: "分析"),
      .init(headline: "使い方まで、\n自分好みに。", detail: "表示や同期を、必要に合わせて調整。", category: "設定"),
    ],
    "ipad": [
      .init(
        headline: "複数端末の状態を、\nひと目に。", detail: "iPhone・iPad・Apple Watchをまとめて見渡す。", category: "ホーム"),
      .init(headline: "詳細データも、\n心地よく。", detail: "記録の数値を大画面で丁寧に確認。", category: "ログ詳細"),
      .init(headline: "長い時間の変化を、\n広い画面で。", detail: "推移を並べて、違いを見つけやすく。", category: "分析"),
      .init(headline: "管理も、\nすっきり。", detail: "必要な設定に迷わずアクセス。", category: "設定"),
    ],
    "watch": [
      .init(headline: "手元で、\n電池を確認。", detail: "", category: "端末"),
      .init(headline: "記録を、\nさっと見る。", detail: "", category: "ログ"),
      .init(headline: "状態が、\nすぐわかる。", detail: "", category: "ヘルス"),
      .init(headline: "必要な数値を、\n手元に。", detail: "", category: "指標"),
    ],
  ],
  "en-US": [
    "iphone": [
      .init(
        headline: "Battery health,\nat a glance.",
        detail: "See everyday records for iPhone and Apple Watch.", category: "HOME"),
      .init(
        headline: "Know what the\nnumbers mean.",
        detail: "Capacity, cycles and diagnostics in one clear view.", category: "DETAILS"),
      .init(
        headline: "See how your\nbattery changes.",
        detail: "Follow capacity and cycle trends over time.", category: "ANALYTICS"),
      .init(
        headline: "Make it work\nfor you.", detail: "Tune the display and sync to fit your needs.",
        category: "SETTINGS"),
    ],
    "ipad": [
      .init(
        headline: "Every device,\none clear view.",
        detail: "See your iPhone, iPad and Apple Watch together.", category: "HOME"),
      .init(
        headline: "The details,\nbeautifully clear.",
        detail: "Take a closer look at every recorded value.", category: "DETAILS"),
      .init(
        headline: "More room to\nsee the trends.", detail: "Compare changes on a spacious display.",
        category: "ANALYTICS"),
      .init(
        headline: "Stay in control,\nsimply.", detail: "Find the settings you need with ease.",
        category: "SETTINGS"),
    ],
    "watch": [
      .init(headline: "Battery health\non your wrist.", detail: "", category: "DEVICES"),
      .init(headline: "Your records,\none glance away.", detail: "", category: "LOGS"),
      .init(headline: "Check your\nbattery health.", detail: "", category: "HEALTH"),
      .init(headline: "Key numbers,\nclose at hand.", detail: "", category: "METRICS"),
    ],
  ],
  "zh-Hans": [
    "iphone": [
      .init(headline: "电池状态，\n一目了然", detail: "随时查看 iPhone 和 Apple Watch 的每日记录。", category: "首页"),
      .init(headline: "读懂每一项\n电池数据", detail: "容量、循环次数和诊断结果，尽在一页。", category: "记录详情"),
      .init(headline: "电池变化，\n有迹可循", detail: "通过图表追踪容量和循环次数的变化。", category: "分析"),
      .init(headline: "按你的习惯\n设置应用", detail: "自由调整显示和同步选项。", category: "设置"),
    ],
    "ipad": [
      .init(headline: "多台设备，\n一屏看清", detail: "一览 iPhone、iPad 和 Apple Watch 的电池状态。", category: "首页"),
      .init(headline: "用大屏\n看清细节", detail: "逐项查看每条记录里的电池数据。", category: "记录详情"),
      .init(headline: "并排对比，\n看清趋势", detail: "在大屏幕上对比不同时期的电池数据。", category: "分析"),
      .init(headline: "常用设置，\n轻松找到", detail: "集中管理显示、同步和数据选项。", category: "设置"),
    ],
    "watch": [
      .init(headline: "抬腕查看\n电池状态", detail: "选择要查看的设备。", category: "设备"),
      .init(headline: "快速浏览\n历史记录", detail: "按日期查看记录。", category: "日志"),
      .init(headline: "电池健康，\n一看便知", detail: "查看电池健康状况。", category: "电池健康"),
      .init(headline: "关键数据，\n抬腕可见", detail: "查看容量和循环次数。", category: "指标"),
    ],
  ],
  "zh-Hant": [
    "iphone": [
      .init(headline: "電池狀態，\n一目瞭然", detail: "隨時查看 iPhone 和 Apple Watch 的每日記錄。", category: "首頁"),
      .init(headline: "讀懂每一項\n電池數據", detail: "容量、循環次數和診斷結果都在同一頁。", category: "記錄詳情"),
      .init(headline: "電池變化，\n有跡可循", detail: "透過圖表追蹤容量和循環次數的變化。", category: "分析"),
      .init(headline: "依照你的習慣\n設定 App", detail: "自由調整顯示與同步選項。", category: "設定"),
    ],
    "ipad": [
      .init(headline: "多部裝置，\n一覽無遺", detail: "一覽 iPhone、iPad 和 Apple Watch 的電池狀態。", category: "首頁"),
      .init(headline: "用大螢幕\n看清細節", detail: "逐一查看每筆記錄裡的電池數據。", category: "記錄詳情"),
      .init(headline: "並排比較，\n看清趨勢", detail: "在大螢幕上比較不同時期的電池數據。", category: "分析"),
      .init(headline: "常用設定，\n輕鬆找到", detail: "集中管理顯示、同步和資料選項。", category: "設定"),
    ],
    "watch": [
      .init(headline: "抬起手腕\n查看電池狀態", detail: "選擇要查看的裝置。", category: "裝置"),
      .init(headline: "快速瀏覽\n歷史記錄", detail: "依日期查看記錄。", category: "記錄"),
      .init(headline: "電池健康度，\n一看就懂", detail: "查看電池健康狀況。", category: "電池健康度"),
      .init(headline: "關鍵數據，\n抬腕就能看", detail: "查看容量和循環次數。", category: "指標"),
    ],
  ],
  "ko": [
    "iphone": [
      .init(headline: "배터리 상태를\n한눈에", detail: "iPhone과 Apple Watch의 일일 기록을 확인하세요.", category: "홈"),
      .init(headline: "숫자로 보는\n배터리 상태", detail: "용량, 사이클 수, 진단 결과를 한 화면에서 보세요.", category: "로그 상세"),
      .init(headline: "배터리 변화를\n그래프로", detail: "용량과 사이클 수의 변화를 따라가 보세요.", category: "분석"),
      .init(headline: "내게 맞는\n사용 환경", detail: "화면 표시와 동기화 방식을 조정하세요.", category: "설정"),
    ],
    "ipad": [
      .init(headline: "여러 기기를\n한 화면에", detail: "iPhone, iPad, Apple Watch를 함께 확인하세요.", category: "홈"),
      .init(headline: "큰 화면으로\n더 자세히", detail: "기록에 담긴 측정값을 하나씩 살펴보세요.", category: "로그 상세"),
      .init(headline: "나란히 보는\n변화 추이", detail: "넓은 화면에서 기간별 변화를 비교하세요.", category: "분석"),
      .init(headline: "필요한 설정을\n더 빠르게", detail: "화면 표시, 동기화, 데이터를 한곳에서 관리하세요.", category: "설정"),
    ],
    "watch": [
      .init(headline: "손목에서 보는\n배터리", detail: "기기를 선택하세요.", category: "기기"),
      .init(headline: "지난 기록을\n빠르게", detail: "날짜별로 기록을 확인하세요.", category: "로그"),
      .init(headline: "배터리 상태를\n바로 확인", detail: "배터리 성능을 확인하세요.", category: "배터리 성능"),
      .init(headline: "꼭 필요한\n수치만", detail: "용량과 사이클 수를 보세요.", category: "측정값"),
    ],
  ],
  "es-MX": [
    "iphone": [
      .init(headline: "Tu batería\nde un vistazo", detail: "Revisa a diario tu iPhone y Apple Watch.", category: "INICIO"),
      .init(headline: "Entiende\ncada cifra", detail: "Capacidad, ciclos y diagnóstico en una vista.", category: "DETALLES"),
      .init(headline: "Así cambia\ntu batería", detail: "Sigue la evolución de la capacidad y los ciclos.", category: "ANÁLISIS"),
      .init(headline: "Todo\na tu gusto", detail: "Ajusta la vista y la sincronización.", category: "AJUSTES"),
    ],
    "ipad": [
      .init(headline: "Tus dispositivos\njuntos", detail: "Ve tu iPhone, iPad y Apple Watch en una pantalla.", category: "INICIO"),
      .init(headline: "Cada dato\ncon claridad", detail: "Explora los valores de cada registro en detalle.", category: "DETALLES"),
      .init(headline: "Compara\nlas tendencias", detail: "Observa los cambios en una pantalla amplia.", category: "ANÁLISIS"),
      .init(headline: "Ajustes\na la mano", detail: "Encuentra fácilmente las opciones que necesitas.", category: "AJUSTES"),
    ],
    "watch": [
      .init(headline: "Tu batería\nen la muñeca", detail: "Elige un dispositivo.", category: "DISPOSITIVOS"),
      .init(headline: "Tu historial\nal instante", detail: "Busca registros por fecha.", category: "REGISTROS"),
      .init(headline: "¿Cómo está\ntu batería?", detail: "Revisa la salud de la batería.", category: "SALUD"),
      .init(headline: "Las cifras\nclave", detail: "Consulta la capacidad y los ciclos.", category: "MÉTRICAS"),
    ],
  ],
  "fr-FR": [
    "iphone": [
      .init(headline: "La batterie\nen un regard", detail: "Suivez votre iPhone et votre Apple Watch au quotidien.", category: "ACCUEIL"),
      .init(headline: "Comprendre\nles chiffres", detail: "Capacité, cycles et diagnostic sur un seul écran.", category: "DÉTAILS"),
      .init(headline: "Suivez\nles tendances", detail: "Observez la capacité et les cycles au fil du temps.", category: "ANALYSE"),
      .init(headline: "À votre\nfaçon", detail: "Adaptez l’affichage et la synchronisation.", category: "RÉGLAGES"),
    ],
    "ipad": [
      .init(headline: "Tous vos\nappareils réunis", detail: "Retrouvez votre iPhone, iPad et Apple Watch côte à côte.", category: "ACCUEIL"),
      .init(headline: "Chaque valeur\nen détail", detail: "Examinez vos relevés sur grand écran.", category: "DÉTAILS"),
      .init(headline: "Comparez\nles courbes", detail: "Repérez les évolutions d’une période à l’autre.", category: "ANALYSE"),
      .init(headline: "Les réglages\nà portée de main", detail: "Accédez rapidement à vos options préférées.", category: "RÉGLAGES"),
    ],
    "watch": [
      .init(headline: "La batterie\nau poignet", detail: "Choisissez un appareil.", category: "APPAREILS"),
      .init(headline: "Vos relevés\nen un regard", detail: "Parcourez vos relevés par date.", category: "RELEVÉS"),
      .init(headline: "Et votre\nbatterie ?", detail: "Vérifiez l’état de la batterie.", category: "ÉTAT"),
      .init(headline: "Les chiffres\nessentiels", detail: "Consultez la capacité et les cycles.", category: "MESURES"),
    ],
  ],
  "de-DE": [
    "iphone": [
      .init(headline: "Dein Akku\nim Blick", detail: "Tägliche Werte für iPhone und Apple Watch.", category: "ÜBERSICHT"),
      .init(headline: "Was die Werte\nverraten", detail: "Kapazität, Ladezyklen und Diagnose auf einen Blick.", category: "DETAILS"),
      .init(headline: "So verändert\nsich dein Akku", detail: "Verfolge Kapazität und Ladezyklen im Zeitverlauf.", category: "ANALYSE"),
      .init(headline: "So, wie es\ndir passt", detail: "Passe Anzeige und Synchronisierung an.", category: "EINSTELLUNGEN"),
    ],
    "ipad": [
      .init(headline: "Alle Geräte\nim Blick", detail: "Sieh iPhone, iPad und Apple Watch nebeneinander.", category: "ÜBERSICHT"),
      .init(headline: "Jeder Wert\nim Detail", detail: "Prüfe deine Einträge auf dem großen Display.", category: "DETAILS"),
      .init(headline: "Mehr Platz\nfür Trends", detail: "Vergleiche Veränderungen in den Diagrammen.", category: "ANALYSE"),
      .init(headline: "Schnell\nzum Ziel", detail: "Finde die passenden Einstellungen direkt.", category: "EINSTELLUNGEN"),
    ],
    "watch": [
      .init(headline: "Dein Akku\nam Handgelenk", detail: "Wähle ein Gerät aus.", category: "GERÄTE"),
      .init(headline: "Ein Blick\nin den Verlauf", detail: "Sieh deine Einträge nach Datum.", category: "EINTRÄGE"),
      .init(headline: "Wie fit ist\ndein Akku?", detail: "Prüfe den Batteriezustand.", category: "ZUSTAND"),
      .init(headline: "Das Wichtigste\nauf einen Blick", detail: "Sieh Kapazität und Ladezyklen.", category: "MESSWERTE"),
    ],
  ],
  "pt-BR": [
    "iphone": [
      .init(headline: "Sua bateria\nde relance", detail: "Veja os registros diários do iPhone e do Apple Watch.", category: "INÍCIO"),
      .init(headline: "Entenda\ncada número", detail: "Capacidade, ciclos e diagnóstico na mesma tela.", category: "DETALHES"),
      .init(headline: "Acompanhe\nas mudanças", detail: "Veja como a capacidade e os ciclos evoluem.", category: "ANÁLISE"),
      .init(headline: "Do seu\njeito", detail: "Ajuste a exibição e a sincronização.", category: "AJUSTES"),
    ],
    "ipad": [
      .init(headline: "Tudo em\numa só tela", detail: "Veja seu iPhone, iPad e Apple Watch lado a lado.", category: "INÍCIO"),
      .init(headline: "Cada dado\nem detalhe", detail: "Confira cada valor registrado na tela maior.", category: "DETALHES"),
      .init(headline: "Compare\nas tendências", detail: "Veja as mudanças ao longo do tempo nos gráficos.", category: "ANÁLISE"),
      .init(headline: "Ajustes\nsempre à mão", detail: "Encontre facilmente as opções que procura.", category: "AJUSTES"),
    ],
    "watch": [
      .init(headline: "A bateria\nno seu pulso", detail: "Escolha um dispositivo.", category: "DISPOSITIVOS"),
      .init(headline: "Seu histórico\nnum instante", detail: "Veja os registros por data.", category: "REGISTROS"),
      .init(headline: "Como está\nsua bateria?", detail: "Confira a saúde da bateria.", category: "SAÚDE"),
      .init(headline: "Os números\nque importam", detail: "Veja a capacidade e os ciclos.", category: "MÉTRICAS"),
    ],
  ],
  "vi": [
    "iphone": [
      .init(headline: "Tình trạng pin\ntrong tầm mắt", detail: "Xem bản ghi hằng ngày của iPhone và Apple Watch.", category: "TRANG CHỦ"),
      .init(headline: "Hiểu rõ\ntừng con số", detail: "Xem dung lượng, chu kỳ và chẩn đoán cùng lúc.", category: "CHI TIẾT"),
      .init(headline: "Pin thay đổi\nra sao?", detail: "Theo dõi dung lượng và số chu kỳ theo thời gian.", category: "PHÂN TÍCH"),
      .init(headline: "Theo cách\ncủa bạn", detail: "Tùy chỉnh hiển thị và đồng bộ hóa.", category: "CÀI ĐẶT"),
    ],
    "ipad": [
      .init(headline: "Mọi thiết bị\ncùng một nơi", detail: "Xem iPhone, iPad và Apple Watch trên cùng màn hình.", category: "TRANG CHỦ"),
      .init(headline: "Xem rõ\ntừng chi tiết", detail: "Kiểm tra từng số đo trên màn hình lớn.", category: "CHI TIẾT"),
      .init(headline: "Dễ so sánh\ncác xu hướng", detail: "Đặt các biểu đồ cạnh nhau để thấy thay đổi.", category: "PHÂN TÍCH"),
      .init(headline: "Cài đặt\ntrong tầm tay", detail: "Tìm nhanh các tùy chọn bạn cần.", category: "CÀI ĐẶT"),
    ],
    "watch": [
      .init(headline: "Xem pin\ntrên cổ tay", detail: "Chọn thiết bị cần xem.", category: "THIẾT BỊ"),
      .init(headline: "Xem nhanh\nlịch sử", detail: "Xem bản ghi theo ngày.", category: "NHẬT KÝ"),
      .init(headline: "Kiểm tra\ntình trạng pin", detail: "Xem tình trạng pin hiện tại.", category: "TÌNH TRẠNG"),
      .init(headline: "Các chỉ số\nquan trọng", detail: "Xem dung lượng và số chu kỳ.", category: "CHỈ SỐ"),
    ],
  ],
  "th": [
    "iphone": [
      .init(headline: "ดูสุขภาพแบตเตอรี่\nได้ในพริบตา", detail: "ดูบันทึกรายวันของ iPhone และ Apple Watch", category: "หน้าหลัก"),
      .init(headline: "เข้าใจความหมาย\nของทุกตัวเลข", detail: "ดูความจุ จำนวนรอบ และผลวินิจฉัยในหน้าเดียว", category: "รายละเอียด"),
      .init(headline: "ติดตามแบตเตอรี่\nที่เปลี่ยนไป", detail: "ดูแนวโน้มความจุและจำนวนรอบจากแผนภูมิ", category: "การวิเคราะห์"),
      .init(headline: "ปรับให้เหมาะ\nกับคุณ", detail: "เลือกการแสดงผลและการเชื่อมข้อมูลได้ตามต้องการ", category: "การตั้งค่า"),
    ],
    "ipad": [
      .init(headline: "หลายอุปกรณ์\nในหน้าจอเดียว", detail: "ดู iPhone, iPad และ Apple Watch พร้อมกัน", category: "หน้าหลัก"),
      .init(headline: "ดูทุกรายละเอียด\nได้ชัดเจน", detail: "ตรวจสอบค่าที่บันทึกไว้ทีละค่าบนจอใหญ่", category: "รายละเอียด"),
      .init(headline: "เทียบแนวโน้ม\nบนจอใหญ่", detail: "วางแผนภูมิข้างกันเพื่อดูความแตกต่าง", category: "การวิเคราะห์"),
      .init(headline: "หาการตั้งค่า\nได้ง่ายขึ้น", detail: "เข้าถึงตัวเลือกที่ต้องการได้อย่างรวดเร็ว", category: "การตั้งค่า"),
    ],
    "watch": [
      .init(headline: "ดูแบตเตอรี่\nบนข้อมือ", detail: "เลือกอุปกรณ์ที่ต้องการดู", category: "อุปกรณ์"),
      .init(headline: "ดูประวัติ\nได้ทันที", detail: "ดูบันทึกตามวันที่", category: "บันทึก"),
      .init(headline: "เช็กสุขภาพ\nแบตเตอรี่", detail: "ดูสุขภาพแบตเตอรี่ปัจจุบัน", category: "สุขภาพแบตเตอรี่"),
      .init(headline: "ค่าที่สำคัญ\nใกล้มือคุณ", detail: "ดูความจุและจำนวนรอบ", category: "ค่าที่วัดได้"),
    ],
  ],
  "tr": [
    "iphone": [
      .init(headline: "Bir bakışta\npil sağlığı", detail: "iPhone ve Apple Watch kayıtlarını her gün görün.", category: "ANA SAYFA"),
      .init(headline: "Sayılar ne\nanlatıyor?", detail: "Kapasite, devir sayısı ve tanı tek ekranda.", category: "AYRINTILAR"),
      .init(headline: "Piliniz nasıl\ndeğişiyor?", detail: "Kapasite ve devir sayısının seyrini izleyin.", category: "ANALİZ"),
      .init(headline: "Size özel\nayarlar", detail: "Görünümü ve eşzamanlamayı özelleştirin.", category: "AYARLAR"),
    ],
    "ipad": [
      .init(headline: "Tüm aygıtlar\ntek ekranda", detail: "iPhone, iPad ve Apple Watch’u yan yana görün.", category: "ANA SAYFA"),
      .init(headline: "Her ölçüm\nçok net", detail: "Her kaydı büyük ekranda ayrıntılı inceleyin.", category: "AYRINTILAR"),
      .init(headline: "Değişimleri\nkarşılaştırın", detail: "Grafikleri yan yana koyup farkları görün.", category: "ANALİZ"),
      .init(headline: "Ayarlara\nkolay erişim", detail: "İhtiyacınız olan seçenekleri hızla bulun.", category: "AYARLAR"),
    ],
    "watch": [
      .init(headline: "Pil bilgileri\nbileğinizde", detail: "Bir aygıt seçin.", category: "AYGITLAR"),
      .init(headline: "Kayıtlar\nbir bakışta", detail: "Kayıtları tarihe göre inceleyin.", category: "GÜNLÜKLER"),
      .init(headline: "Piliniz\nne durumda?", detail: "Pil sağlığını kontrol edin.", category: "PİL SAĞLIĞI"),
      .init(headline: "Önemli\ndeğerler", detail: "Kapasiteyi ve devir sayısını görün.", category: "ÖLÇÜMLER"),
    ],
  ],
]

func usage() -> Never {
  fputs(
    "Usage: swift scripts/compose-store-screenshots.swift RAW_SCREENSHOTS_DIR OUTPUT_DIR\n", stderr)
  exit(2)
}
guard CommandLine.arguments.count == 3 else { usage() }
let sourceRoot = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let outputRoot = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let fileManager = FileManager.default
let expectedNames: [String: [String]] = [
  "iphone": ["01_home", "02_details", "03_analytics", "04_settings"],
  "ipad": ["01_home", "02_details", "03_analytics", "04_settings"],
  "duo_outer": ["01_home", "02_details", "03_analytics", "04_settings"],
  "duo_inner": ["01_home", "02_details", "03_analytics", "04_settings"],
  "watch": ["01_devices", "02_logs", "03_health", "04_metrics"],
]
let expectedSizes: [String: CGSize] = [
  "iphone": CGSize(width: 1320, height: 2868),
  "ipad": CGSize(width: 2064, height: 2752),
  "duo_outer": CGSize(width: 1398, height: 2034),
  "duo_inner": CGSize(width: 2007, height: 2853),
  "watch": CGSize(width: 416, height: 496),
]

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat((hex >> 16) & 255) / 255,
    green: CGFloat((hex >> 8) & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rectFromTop(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, canvas: CGSize)
  -> NSRect
{
  NSRect(x: x, y: canvas.height - y - height, width: width, height: height)
}

func drawText(
  _ value: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat,
  size: CGFloat, weight: NSFont.Weight, ink: NSColor, canvas: CGSize,
  lineSpacing: CGFloat = 0
) {
  let paragraph = NSMutableParagraphStyle()
  paragraph.lineBreakMode = .byWordWrapping
  paragraph.lineSpacing = lineSpacing
  let font = NSFont.systemFont(ofSize: size, weight: weight)
  let attributes: [NSAttributedString.Key: Any] = [
    .font: font, .foregroundColor: ink, .paragraphStyle: paragraph,
  ]
  (value as NSString).draw(
    in: rectFromTop(x, y, width, height, canvas: canvas), withAttributes: attributes)
}

func drawArtwork(source: NSImage, kind: String, message: Message, index: Int, destination: URL)
  throws
{
  let expected = expectedSizes[kind]!
  func matchesDuo(_ size: CGSize) -> Bool {
    kind == "duo_inner" && abs(source.size.width - size.width) <= 1
      && abs(source.size.height - size.height) <= 1
  }
  let landscapeDuo = matchesDuo(CGSize(width: 2853, height: 2007))
  guard source.size == expected || landscapeDuo || matchesDuo(expected) else {
    throw NSError(
      domain: "ScreenshotDesign", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "Unexpected \(kind) input size: \(source.size)"])
  }
  let canvas = landscapeDuo ? CGSize(width: 2853, height: 2007) : expected
  let isWatch = kind == "watch"
  let isDuo = kind.hasPrefix("duo_")
  let scale: CGFloat =
    isWatch ? 1 : (landscapeDuo ? 1.5 : (isDuo ? canvas.width / 1320 : (kind == "ipad" ? 1.55 : 1)))
  let accent = color(0x46D477)
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(canvas.width),
    pixelsHigh: Int(canvas.height), bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
    throw NSError(
      domain: "ScreenshotDesign", code: 2,
      userInfo: [NSLocalizedDescriptionKey: "Cannot create graphics context"])
  }
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = graphics
  graphics.imageInterpolation = .high

  let full = NSRect(origin: .zero, size: canvas)
  NSGradient(starting: color(0x111C1A), ending: color(0x080B10))!.draw(in: full, angle: 90)
  let glowSize =
    isWatch
    ? CGSize(width: 280, height: 250)
    : CGSize(width: canvas.width * 0.95, height: canvas.width * 0.8)
  let glowRect = NSRect(
    x: canvas.width * 0.52, y: canvas.height - glowSize.height * 1.1,
    width: glowSize.width, height: glowSize.height)
  let glow = NSBezierPath(ovalIn: glowRect)
  NSGradient(
    starting: color(0x1A8655, alpha: isWatch ? 0.24 : 0.22), ending: color(0x1A8655, alpha: 0))!
    .draw(in: glow, relativeCenterPosition: .zero)

  let margin: CGFloat = isWatch ? 27 : (isDuo ? 70 * scale : (kind == "ipad" ? 134 : 94))
  let top: CGFloat = isWatch ? 21 : (isDuo ? 45 * scale : (kind == "ipad" ? 95 : 108))
  let dotSize: CGFloat = isWatch ? 7 : 13 * scale
  accent.setFill()
  NSBezierPath(
    ovalIn: rectFromTop(margin, top + (isWatch ? 6 : 15), dotSize, dotSize, canvas: canvas)
  ).fill()
  drawText(
    "MOCHILOG", x: margin + dotSize + (isWatch ? 8 : 18), y: top,
    width: canvas.width * 0.55, height: isWatch ? 26 : 50 * scale,
    size: isWatch ? 13 : 30 * scale, weight: .bold, ink: color(0xE4F3E9), canvas: canvas)
  let number = String(format: "%02d", index + 1)
  drawText(
    number, x: canvas.width - margin - (isWatch ? 34 : 78 * scale), y: top,
    width: isWatch ? 34 : 78 * scale, height: isWatch ? 25 : 45 * scale,
    size: isWatch ? 13 : 27 * scale, weight: .medium, ink: color(0x8AA69B), canvas: canvas)

  if isWatch {
    drawText(
      message.headline, x: margin, y: 55, width: canvas.width - 2 * margin,
      height: 76, size: 28, weight: .bold, ink: color(0xF7FBF8), canvas: canvas, lineSpacing: 0)
    let bar = rectFromTop(margin, 132, 34, 3, canvas: canvas)
    accent.setFill()
    NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
  } else if landscapeDuo {
    drawText(
      message.headline, x: margin, y: 410, width: 820, height: 300,
      size: 92, weight: .bold, ink: color(0xF7FBF8), canvas: canvas, lineSpacing: 12)
    drawText(
      message.detail, x: margin, y: 760, width: 800, height: 190,
      size: 36, weight: .regular, ink: color(0xA8B9B0), canvas: canvas, lineSpacing: 8)
    color(0x4A6A5A, alpha: 0.75).setFill()
    NSBezierPath(
      roundedRect: rectFromTop(margin, 1020, 800, 3, canvas: canvas), xRadius: 1, yRadius: 1
    ).fill()
    drawText(
      message.category, x: margin, y: 1055, width: 800, height: 65,
      size: 38, weight: .semibold, ink: accent, canvas: canvas)
  } else {
    let headlineY: CGFloat = isDuo ? 120 * scale : (kind == "ipad" ? 193 : 211)
    let headlineSize: CGFloat = isDuo ? 70 * scale : (kind == "ipad" ? 106 : 98)
    drawText(
      message.headline, x: margin, y: headlineY,
      width: canvas.width - margin * 2,
      height: isDuo ? 175 * scale : (kind == "ipad" ? 280 : 260),
      size: headlineSize, weight: .bold, ink: color(0xF7FBF8), canvas: canvas,
      lineSpacing: 7)
    let detailY: CGFloat = isDuo ? 300 * scale : (kind == "ipad" ? 486 : 475)
    drawText(
      message.detail, x: margin, y: detailY,
      width: canvas.width - margin * 2, height: isDuo ? 70 * scale : (kind == "ipad" ? 94 : 135),
      size: isDuo ? 27 * scale : (kind == "ipad" ? 40 : 39), weight: .regular,
      ink: color(0xA8B9B0), canvas: canvas)
    let lineY: CGFloat = isDuo ? 390 * scale : (kind == "ipad" ? 617 : 650)
    color(0x4A6A5A, alpha: 0.75).setFill()
    NSBezierPath(
      roundedRect: rectFromTop(margin, lineY, canvas.width - margin * 2, 2, canvas: canvas),
      xRadius: 1, yRadius: 1
    ).fill()
    drawText(
      message.category, x: margin, y: lineY + 20,
      width: canvas.width - margin * 2, height: 55,
      size: kind == "ipad" ? 31 : 30, weight: .semibold,
      ink: accent, canvas: canvas)
  }

  let screenshotY: CGFloat =
    landscapeDuo ? 400 : (isWatch ? 155 : (isDuo ? 470 * scale : (kind == "ipad" ? 720 : 765)))
  let screenshotWidth =
    landscapeDuo
    ? 1720
    : (isDuo || isWatch)
      ? min(
        canvas.width - (isWatch ? 40 : 120 * scale),
        (canvas.height - screenshotY - (isWatch ? 20 : 70 * scale)) * canvas.width / canvas.height)
      : canvas.width - 2 * (isWatch ? 20 : (kind == "ipad" ? 115 : 93))
  let screenshotX =
    landscapeDuo ? canvas.width - margin - screenshotWidth : (canvas.width - screenshotWidth) / 2
  let screenshotHeight = screenshotWidth * source.size.height / source.size.width
  let screenshotRect = rectFromTop(
    screenshotX, screenshotY, screenshotWidth, screenshotHeight, canvas: canvas)
  let radius: CGFloat = isWatch ? 40 : (kind == "ipad" ? 73 : 92)
  let bezel = NSBezierPath(
    roundedRect: screenshotRect.insetBy(dx: -3, dy: -3),
    xRadius: radius + 3, yRadius: radius + 3)
  color(0x668575, alpha: isWatch ? 0.6 : 0.42).setStroke()
  bezel.lineWidth = isWatch ? 2 : 4
  bezel.stroke()
  NSGraphicsContext.saveGraphicsState()
  NSBezierPath(roundedRect: screenshotRect, xRadius: radius, yRadius: radius).addClip()
  source.draw(
    in: screenshotRect, from: NSRect(origin: .zero, size: source.size),
    operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
  NSGraphicsContext.restoreGraphicsState()

  graphics.flushGraphics()
  NSGraphicsContext.restoreGraphicsState()
  // App Store images must not carry an alpha channel. AppKit drawing needs
  // RGBA; encode a separate RGB bitmap after painting the opaque background.
  let rgb = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(canvas.width),
    pixelsHigh: Int(canvas.height), bitsPerSample: 8, samplesPerPixel: 3,
    hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  let input = bitmap.bitmapData!
  let output = rgb.bitmapData!
  for y in 0..<Int(canvas.height) {
    for x in 0..<Int(canvas.width) {
      let src = y * bitmap.bytesPerRow + x * 4
      let dst = y * rgb.bytesPerRow + x * 3
      output[dst] = input[src]
      output[dst + 1] = input[src + 1]
      output[dst + 2] = input[src + 2]
    }
  }
  guard let data = rgb.representation(using: .png, properties: [:]) else {
    throw NSError(
      domain: "ScreenshotDesign", code: 3,
      userInfo: [NSLocalizedDescriptionKey: "Cannot encode PNG"])
  }
  try data.write(to: destination, options: .atomic)
}

var count = 0
for locale in copy.keys.sorted() {
  for kind in ["iphone", "ipad", "duo_outer", "duo_inner", "watch"] {
    let names = expectedNames[kind]!
    let messages = copy[locale]![kind.hasPrefix("duo_") ? "iphone" : kind]!
    for (index, screenName) in names.enumerated() {
      let filename = "\(kind)_\(screenName).png"
      let input = sourceRoot.appendingPathComponent(locale).appendingPathComponent(filename)
      guard fileManager.fileExists(atPath: input.path) else { continue }
      guard var screenshot = NSImage(contentsOf: input) else {
        throw NSError(
          domain: "ScreenshotDesign", code: 4,
          userInfo: [NSLocalizedDescriptionKey: "Cannot read \(input.path)"])
      }
      if kind == "duo_inner",
        let imageSource = CGImageSourceCreateWithURL(input as CFURL, nil),
        let oriented = CGImageSourceCreateThumbnailAtIndex(
          imageSource, 0,
          [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2853,
          ] as CFDictionary)
      {
        // XCTest can encode the active inner display with EXIF rotation and
        // one fewer edge pixel. Keep the UI intact; normalize its orientation
        // and fit it proportionally within an exact App Store canvas.
        screenshot = NSImage(
          cgImage: oriented, size: CGSize(width: oriented.width, height: oriented.height))
      }
      let folder = outputRoot.appendingPathComponent(locale, isDirectory: true)
      try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
      try drawArtwork(
        source: screenshot, kind: kind, message: messages[index],
        index: index, destination: folder.appendingPathComponent(filename))
      count += 1
      print("Created \(locale)/\(filename)")
    }
  }
}
guard count > 0 else {
  fputs("No screenshots were found in \(sourceRoot.path)\n", stderr)
  exit(1)
}
print("\(count) App Store artwork files saved to \(outputRoot.path)")
