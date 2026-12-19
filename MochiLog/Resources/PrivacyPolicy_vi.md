# Chính sách quyền riêng tư của MochiLog

## 1. Dữ liệu được xử lý

MochiLog xử lý ngay trên thiết bị các nhật ký phân tích của iPhone, iPad và Apple Watch do người dùng chọn. Ứng dụng lưu bản ghi pin, kiểu máy, ngày, dung lượng, khu vực phân phối sản phẩm và các mã định danh dùng để phân biệt từng thiết bị vật lý. Nhật ký phân tích gốc có thể chứa thông tin khác về thiết bị và cách sử dụng. Các cài đặt và bản ghi thường được lưu trên thiết bị của người dùng. Nhật ký phân tích và bản ghi không tự động được gửi cho nhà phát triển.

## 2. Đồng bộ hóa và chuyển dữ liệu tùy chọn

Khi bật đồng bộ hóa iCloud, các bản ghi được đồng bộ hóa qua cơ sở dữ liệu iCloud riêng của người dùng giữa các thiết bị dùng cùng một Tài khoản Apple. Bản ghi có thể được gửi đến ứng dụng trên Apple Watch đã ghép đôi. Các thao tác xuất, chia sẻ tệp và nhập sử dụng dữ liệu do người dùng chọn. Với tính năng chuyển từ máy Mac bản beta dành cho iOS/iPadOS 27 và macOS 27, máy Mac đã ghép đôi thu thập và lưu tạm nhật ký phân tích khi thiết bị di động đang mở khóa, sau đó mã hóa và gửi nhật ký đến MochiLog trên cùng mạng cục bộ. Máy Mac và thiết bị di động trao đổi dữ liệu ghép đôi, trạng thái chuyển và thông tin chẩn đoán. Tính năng chuyển từ máy Mac không gửi nhật ký đến máy chủ của nhà phát triển. Ứng dụng trên máy Mac kết nối với GitHub để kiểm tra bản cập nhật. GitHub có thể nhận thông tin mạng như địa chỉ IP. Ứng dụng đồng hành bản alpha cho Windows 11 cũng chuyển nhật ký từ máy tính đã ghép đôi đến MochiLog qua kết nối mã hóa.

Khi bật tính năng Pin hiện tại, máy tính đã ghép đôi đọc các trường số chu kỳ và dung lượng hiện tại từ dịch vụ chẩn đoán của thiết bị, sau đó mã hóa và gửi đến ứng dụng di động. Các giá trị này chỉ nằm trong bộ nhớ, không được lưu vào lịch sử, bản ghi pin, iCloud hay nhật ký chẩn đoán hỗ trợ. Tính năng này mặc định tắt và độc lập với việc thu thập, lưu giữ tệp phân tích hằng ngày. Nếu sử dụng VPN do người dùng thiết lập, chẳng hạn như Tailscale, các điều khoản và quy định xử lý dữ liệu của dịch vụ đó cũng được áp dụng.

Từ phiên bản 4.1.0, MochiLog tải về dữ liệu tham chiếu của thiết bị như tên kiểu máy và dung lượng tiêu chuẩn. Phiên bản này ưu tiên bản sao trên trang web MochiLog (Cloudflare) và thử GitHub nếu không tải về hoặc xác minh được dữ liệu. Tính năng tự động kiểm tra được bật theo mặc định và có thể tắt trong cài đặt. Người dùng cũng có thể kiểm tra thủ công. Yêu cầu không chứa bản ghi, nhật ký phân tích hay mã định danh thiết bị vật lý, nhưng mỗi dịch vụ được kết nối có thể nhận thông tin mạng thông thường như địa chỉ IP. Dữ liệu tham chiếu đã xác minh được lưu trong bộ nhớ đệm trên thiết bị để dùng ngoại tuyến.

## 3. Yêu cầu hỗ trợ

Khi người dùng gửi email hỗ trợ, nhà phát triển nhận được biệt danh, địa chỉ email, nội dung và tệp đính kèm do người dùng cung cấp. Khi gửi email hỗ trợ về tính năng chuyển từ máy Mac, ứng dụng đính kèm phiên bản hệ điều hành và ứng dụng, kiểu máy, trạng thái chuyển, mã định danh thiết bị, lỗi và các sự kiện chẩn đoán gần đây trên thiết bị di động và máy Mac. Sự kiện có thể chứa tên hoặc đường dẫn tệp. Hãy xem lại email trước khi gửi. Nhà cung cấp dịch vụ email của người dùng và nhà phát triển đều xử lý thư. Thông tin hỗ trợ được lưu trong thời gian cần thiết để giải quyết yêu cầu và duy trì hồ sơ cần thiết. Yêu cầu xóa sẽ được thực hiện, trừ trường hợp pháp luật bắt buộc lưu giữ.

## 4. Lưu trữ và xóa dữ liệu

Có thể xóa bản ghi trên thiết bị di động bằng các chức năng xóa của ứng dụng. Tắt đồng bộ hóa iCloud không tự động xóa bản ghi đã lưu trên iCloud hoặc thiết bị khác. Trên máy Mac, nhật ký đang chờ và thông tin ghép đôi được lưu trong Application Support và có thể vẫn còn nếu chỉ xóa ứng dụng. Hãy liên hệ bộ phận hỗ trợ để được trợ giúp xóa dữ liệu trên máy Mac. Việc cài đặt lại, bản sao lưu hệ điều hành và cài đặt iCloud ảnh hưởng đến dữ liệu còn lại hoặc có thể khôi phục. Theo mặc định, ứng dụng đồng hành trên máy Mac và Windows xóa nhật ký gốc sau khi ứng dụng di động xác nhận đã nhận. Nếu bật lưu giữ, nhật ký đã xác nhận được giữ với giới hạn mặc định là 500 MB và một tháng. Có thể điều chỉnh cả hai giới hạn, xuất, gửi lại thủ công hoặc xóa các nhật ký này. Nhật ký đang chờ xác nhận không thuộc phạm vi dọn dẹp tự động hay xóa thủ công.

## 5. Dịch vụ bên ngoài và thay đổi chính sách

MochiLog không sử dụng quảng cáo, SDK theo dõi hoặc SDK của bên thứ ba để phân tích việc sử dụng. Các khoản ủng hộ tự nguyện trong phiên bản App Store sử dụng StoreKit của Apple. Cloudflare cung cấp nội dung trang web và có thể xử lý thông tin mạng như địa chỉ IP khi có người truy cập. Nếu chính sách thay đổi, trang web và tài liệu trong ứng dụng sẽ được cập nhật kèm ngày sửa đổi.

## 6. Liên hệ

Nếu có thắc mắc về chính sách hoặc muốn yêu cầu xóa email hỗ trợ, hãy liên hệ support@mochilog.ryuya-dev.net.

Ngày sửa đổi: 2026-12-19

Chế độ xem đầy đủ các trường thông tin pin cũng có thể xử lý siêu dữ liệu sản xuất, mã định danh pin và cờ trạng thái trong bộ nhớ. Chế độ này hiển thị tên và giá trị gốc từ API mà không tự suy đoán đơn vị. Các trường này không được lưu hay đính kèm vào nhật ký hỗ trợ và được chuyển dưới dạng mã hóa qua kết nối đã ghép đôi.

Tính năng chia sẻ nhật ký qua máy tính chỉ chuyển nhật ký đã mã hóa của thiết bị khác khi cả hai thiết bị đã ghép đôi với cùng một máy tính, đều bật đồng bộ hóa iCloud và được xác nhận dùng cùng một Tài khoản Apple. Việc đối chiếu sử dụng giá trị băm tạo từ mã người dùng CloudKit riêng của ứng dụng. ID Apple, email và mã người dùng gốc không được gửi đến máy tính. Giá trị băm này là mã đối chiếu tài khoản và không đảm bảo tính ẩn danh. Sự đồng ý được lưu tạm trong bộ nhớ máy tính và bị thu hồi khi tắt đồng bộ hóa hoặc thay đổi tài khoản. Nếu một thiết bị không thể kết nối, việc thu hồi không diễn ra ngay và sự đồng ý gần nhất có thể còn hiệu lực tối đa 15 phút. Bản ghi giữ nguyên danh tính thiết bị nguồn. Nhật ký không được gửi đến máy chủ của nhà phát triển.

Tính năng thu thập tùy chọn ngay trên thiết bị xác thực với dịch vụ chẩn đoán của thiết bị này qua tuyến VPN cục bộ/bộ phản xạ. Thông tin xác thực ghép đôi hệ điều hành được giữ trong Chuỗi khóa chỉ trên thiết bị này và được sử dụng lại theo lựa chọn rõ ràng qua kết nối máy tính đã xác thực và mã hóa, hoặc do người dùng nhập vào. Khóa và tệp phân tích không được gửi đến máy chủ của nhà phát triển. Tệp tạm được xóa sau khi nhập thành công. Số đo hiện tại của thiết bị khác dùng cùng máy tính chỉ được chia sẻ sau khi xác nhận cả hai thiết bị đều bật đồng bộ hóa iCloud và dùng cùng một Tài khoản Apple. Số đo không được lưu vào lịch sử, iCloud hay nhật ký chẩn đoán. Tính năng tự động kiểm tra bản cập nhật trên máy tính mặc định tắt và sẽ kết nối với GitHub khi được bật. Cách thức xử lý dữ liệu của dịch vụ VPN bạn sử dụng cũng được áp dụng.

Trên iOS/iPadOS 27 trở lên, khi được người dùng chấp thuận rõ ràng trong Cài đặt, ứng dụng có thể tạo thông tin xác thực ghép đôi hệ điều hành cho thiết bị này mà không cần nhập tệp từ máy tính. Mã xác nhận chỉ hiển thị trong lúc ghép đôi ở ứng dụng, giao diện tác vụ hệ thống và thông báo được cho phép. Mã không có trong dữ liệu chẩn đoán hay tệp đính kèm hỗ trợ. Khi hủy hoặc hoàn tất, ứng dụng dừng thông báo và ngừng lắng nghe kết nối. Thông tin xác thực vẫn nằm trong Chuỗi khóa chỉ trên thiết bị này và không được gửi đến thiết bị khác hay máy chủ của nhà phát triển.
