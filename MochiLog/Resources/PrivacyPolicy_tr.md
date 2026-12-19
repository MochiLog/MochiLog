# MochiLog Gizlilik Politikası

## 1. İşlenen veriler

MochiLog, kullanıcının seçtiği iPhone, iPad ve Apple Watch analiz günlüklerini aygıtta işler. Pil kayıtlarını, modeli, tarihi, kapasiteyi, ürün bölgesini ve fiziksel aygıtları birbirinden ayırt etmeye yarayan tanıtıcıları saklar. Özgün analiz günlükleri aygıta ve kullanıma ilişkin başka bilgiler içerebilir. Ayarlar ve kayıtlar genellikle kullanıcının aygıtında saklanır. Analiz günlükleri ve kayıtlar geliştiriciye otomatik olarak gönderilmez.

## 2. İsteğe bağlı eşzamanlama ve aktarım

iCloud eşzamanlama açıldığında kayıtlar, aynı Apple Hesabını kullanan aygıtlar arasında kullanıcının özel iCloud veri tabanı üzerinden eşzamanlanır. Kayıtlar eşlenmiş Apple Watch’taki uygulamaya gönderilebilir. Dışa aktarma, dosya paylaşma ve içe aktarma işlemlerinde kullanıcının seçtiği veriler kullanılır. iOS/iPadOS 27 ve macOS 27 için Mac’ten aktarım özelliğinin beta sürümünde, eşlenmiş Mac mobil aygıtın kilidi açıkken analiz günlüklerini toplayıp geçici olarak saklar. Ardından günlükleri şifreleyerek aynı yerel ağdaki MochiLog’a gönderir. Mac ve mobil aygıt eşleme verilerini, aktarım durumunu ve tanı bilgilerini karşılıklı olarak iletir. Mac’ten aktarım, günlükleri geliştiricinin sunucusuna göndermez. Mac uygulaması güncellemeleri denetlemek için GitHub’a bağlanır. GitHub, IP adresi gibi ağ bilgilerini alabilir. Windows 11 yardımcı uygulamasının alfa sürümü de eşlenmiş bilgisayardaki günlükleri şifreli olarak MochiLog’a gönderir.

Anlık Pil özelliği açıldığında eşlenmiş bilgisayar, aygıtın tanı servisinden güncel devir sayısı ve kapasite alanlarını okuyup şifreleyerek mobil uygulamaya gönderir. Bu değerler yalnızca bellekte tutulur. Geçmişe, pil kayıtlarına, iCloud’a veya destek amaçlı tanı günlüklerine kaydedilmez. Bu ayar başlangıçta kapalıdır ve günlük analiz dosyalarının toplanıp saklanmasından bağımsızdır. İletişim için kullanıcının ayarladığı Tailscale gibi bir VPN kullanılıyorsa o servisin koşulları ve veri işleme uygulamaları da geçerlidir.

MochiLog, 4.1.0 sürümünden bu yana model adları ve standart kapasiteler gibi aygıt referans verilerini indirir. Bu sürüm önce MochiLog web sitesindeki kopyaya (Cloudflare) erişir. İndirme veya doğrulama başarısız olursa GitHub’ı dener. Otomatik denetim başlangıçta açıktır ve ayarlardan kapatılabilir. Elle denetim de yapılabilir. İstekler kayıtları, analiz günlüklerini veya fiziksel aygıt tanıtıcılarını içermez ancak bağlantı kurulan her servis IP adresi gibi olağan ağ bilgilerini alabilir. Doğrulanmış referans verileri çevrimdışı kullanım için aygıtta önbelleğe alınır.

## 3. Destek istekleri

Kullanıcı destek e-postası gönderirse geliştirici, kullanıcının sağladığı takma adı, e-posta adresini, iletiyi ve ekleri alır. Mac’ten aktarımla ilgili destek e-postası gönderilirken işletim sistemi ve uygulama sürümleri, model, aktarım durumu, aygıt tanıtıcıları, hatalar ve mobil aygıt ile Mac’teki son tanı olayları iletiye eklenir. Olaylar dosya adları veya yolları içerebilir. Göndermeden önce e-postayı gözden geçirin. İletiyi kullanıcının ve geliştiricinin e-posta sağlayıcıları işler. Destek bilgileri, isteği karşılamak ve gerekli kayıtları tutmak için gereken süre boyunca saklanır. Yasal saklama zorunluluğu bulunmadıkça silme istekleri yerine getirilir.

## 4. Saklama ve silme

Mobil aygıttaki kayıtlar uygulamanın silme seçenekleriyle silinebilir. iCloud eşzamanlamayı kapatmak iCloud’da veya başka bir aygıtta saklanan kayıtları otomatik olarak silmez. Mac’te bekleyen günlükler ve eşleme bilgileri Application Support klasöründe saklanır ve yalnızca uygulama silinirse burada kalabilir. Mac’teki verileri silme konusunda yardım almak için destekle iletişime geçin. Yeniden yükleme, işletim sistemi yedekleri ve iCloud ayarları hangi verilerin kalacağını veya geri yüklenebileceğini etkiler. Saptanmış olarak Mac ve Windows yardımcı uygulamaları, mobil uygulama alındığını onayladığında ham günlüğü siler. Saklama açıksa onaylanan günlükler başlangıçta en fazla 500 MB ve bir ay süreyle saklanır. Her iki sınır da ayarlanabilir. Bu günlükler dışa aktarılabilir, elle yeniden gönderilebilir veya silinebilir. Alındığı henüz onaylanmamış günlükler otomatik temizleme ve elle silme işlemlerine dahil edilmez.

## 5. Harici servisler ve değişiklikler

MochiLog reklam, takip SDK’sı veya üçüncü taraf kullanım analizi SDK’sı kullanmaz. App Store sürümündeki isteğe bağlı bahşişler için Apple’ın StoreKit altyapısı kullanılır. Web sitesini sunan Cloudflare, site ziyaret edildiğinde IP adresi gibi ağ bilgilerini işleyebilir. Bu politika değişirse web sitesi ve uygulama içindeki belgeler, değişiklik tarihiyle birlikte güncellenir.

## 6. İletişim

Politikayla ilgili sorularınız veya destek e-postalarının silinmesine ilişkin istekleriniz için support@mochilog.ryuya-dev.net adresine yazın.

Güncelleme tarihi: 2026-12-19

Tüm pil alanlarını gösteren ekran, üretim üst verilerini, pil tanıtıcılarını ve durum bayraklarını da bellekte işleyebilir. Özgün API adları ve değerleri, birimler tahmin edilmeden gösterilir. Bu alanlar kaydedilmez ve destek günlüklerine eklenmez. Mevcut eşleme üzerinden şifreli olarak aktarılır.

Bilgisayar üzerinden günlük paylaşımı, başka bir aygıtın günlüklerini yalnızca iki aygıt da aynı bilgisayarla eşlenmişse, ikisinde de iCloud eşzamanlama açıksa ve aynı Apple Hesabını kullandıkları doğrulanmışsa şifreli olarak iletebilir. Eşleştirme için uygulamaya özgü CloudKit kullanıcı kimliğinden türetilen bir özet değeri kullanılır. Apple Kimliği, e-posta adresi ve özgün kullanıcı kimliği bilgisayara gönderilmez. Özet değeri hesapları eşleştiren bir tanıtıcıdır ve anonimliği garanti etmez. Onay geçici olarak bilgisayarın belleğinde tutulur, eşzamanlama kapatıldığında veya hesap değiştiğinde geri alınır. Aygıt bağlantı kuramıyorsa onay hemen geri alınamayabilir ve son onay 15 dakikaya kadar geçerli kalabilir. Kayıtlar kaynak aygıtın kimliğini korur. Günlükler geliştiricinin sunucusuna gönderilmez.

İsteğe bağlı aygıt içi veri alma özelliği, yerel VPN/yansıtıcı yolu üzerinden bu aygıtın tanı servisinde kimlik doğrular. İşletim sistemi eşleme kimlik bilgileri yalnızca bu aygıta ait Anahtar Zinciri’nde tutulur. Bu bilgiler, kullanıcının açık seçimiyle şifrelenmiş ve kimliği doğrulanmış bir bilgisayar bağlantısı üzerinden yeniden kullanılır veya kullanıcı tarafından içe aktarılır. Anahtarlar ve analiz dosyaları geliştiricinin sunucusuna gönderilmez. İçe aktarma başarıyla tamamlandığında geçici dosyalar kaldırılır. Aynı bilgisayarı kullanan başka bir aygıtın anlık ölçümleri, yalnızca iki aygıtta da iCloud eşzamanlamanın açık olduğu ve aynı Apple Hesabının kullanıldığı doğrulandıktan sonra paylaşılır. Ölçümler geçmişe, iCloud’a veya tanı günlüklerine kaydedilmez. Bilgisayarda otomatik güncelleme denetimi başlangıçta kapalıdır, açıldığında GitHub’a bağlanır. VPN servisinizin veri işleme uygulamaları da geçerlidir.

iOS/iPadOS 27 veya sonraki sürümlerde Ayarlar’da açıkça onay verirseniz uygulama, bilgisayardan dosya aktarmadan bu aygıtın işletim sistemi eşleme kimlik bilgisini oluşturabilir. Doğrulama kodu yalnızca eşleme sırasında uygulamada, sistemin görev arayüzünde ve izin verilen bildirimlerde gösterilir. Tanı verilerine veya destek eklerine dahil edilmez. İşlem iptal edildiğinde veya tamamlandığında bildirimler ve bağlantı dinleme sona erer. Kimlik bilgileri yalnızca bu aygıta ait Anahtar Zinciri’nde kalır, başka bir aygıta veya geliştiricinin sunucusuna gönderilmez.
