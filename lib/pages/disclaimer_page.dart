import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_locale.dart';
import '../store.dart';

/// 目前免責協議版本與更新日期
const disclaimerVersion = 'v1.0';
const disclaimerUpdatedAt = '2026-12-19';
const disclaimerRequiredSeconds = 30;
const disclaimerSettingsKey = 'disclaimerAcceptedVersion';

/// 使用者是否已同意目前版本的免責協議
bool get isDisclaimerAccepted =>
    AppStore.instance.getS(disclaimerSettingsKey) == disclaimerVersion;

/// 完整免責協議頁面：
/// - [blocking] 為 true（首次使用）：不可返回跳過，強制倒數 30 秒後才可點擊「我已閱讀並同意」。
/// - [blocking] 為 false（從「我的」檢視）：可直接閱讀與關閉。
class DisclaimerPage extends StatefulWidget {
  final bool blocking;
  final int requiredSeconds;
  const DisclaimerPage({
    super.key,
    this.blocking = true,
    this.requiredSeconds = disclaimerRequiredSeconds,
  });

  @override
  State<DisclaimerPage> createState() => _DisclaimerPageState();
}

class _DisclaimerPageState extends State<DisclaimerPage> {
  late int _remaining = widget.blocking ? widget.requiredSeconds : 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.blocking && _remaining > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        if (_remaining <= 1) {
          t.cancel();
          setState(() => _remaining = 0);
        } else {
          setState(() => _remaining--);
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _accept() async {
    await AppStore.instance.set(disclaimerSettingsKey, disclaimerVersion);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final total = widget.requiredSeconds <= 0 ? 1 : widget.requiredSeconds;
    final progress = widget.blocking ? ((total - _remaining) / total).clamp(0.0, 1.0) : 1.0;

    return PopScope(
      canPop: !widget.blocking,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !widget.blocking,
          title: Text(tr('免責協議')),
          centerTitle: widget.blocking,
        ),
        body: Column(
          children: [
            if (widget.blocking && _remaining > 0)
              LinearProgressIndicator(value: progress, minHeight: 3),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            tr('協議版本：$disclaimerVersion · 更新日期：$disclaimerUpdatedAt'),
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          tr('閱讀前的重要說明'),
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 12),
                        for (final block in _blocks) _buildBlock(context, block),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: cs.surface,
                  border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5))),
                ),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: widget.blocking
                        ? Row(children: [
                            Expanded(
                              flex: 2,
                              child: OutlinedButton(
                                onPressed: () => SystemNavigator.pop(),
                                child: Text(tr('不同意並退出')),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              flex: 3,
                              child: FilledButton(
                                onPressed: _remaining == 0 ? _accept : null,
                                child: Text(
                                  _remaining > 0
                                      ? tr('請閱讀協議（$_remaining 秒）')
                                      : tr('我已閱讀並同意'),
                                ),
                              ),
                            ),
                          ])
                        : SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: () => Navigator.pop(context),
                              child: Text(tr('我知道了')),
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBlock(BuildContext context, _DisclaimerBlock block) {
    final cs = Theme.of(context).colorScheme;
    if (block.heading) {
      return Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Text(
          tr(block.text),
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
            height: 1.4,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text.rich(
        _parseInline(
          tr(block.text),
          TextStyle(
            fontSize: 14,
            height: 1.65,
            color: cs.onSurface.withValues(alpha: 0.9),
          ),
        ),
      ),
    );
  }
}

class _DisclaimerBlock {
  final String text;
  final bool heading;
  const _DisclaimerBlock(this.text, {this.heading = false});
}

/// 把文字裡的 `***粗斜***` / `**粗體**` 轉成對應的 TextSpan（保留原文一字不差）。
TextSpan _parseInline(String raw, TextStyle base) {
  final spans = <InlineSpan>[];
  final re = RegExp(r'\*\*\*(.+?)\*\*\*|\*\*(.+?)\*\*');
  var last = 0;
  for (final m in re.allMatches(raw)) {
    if (m.start > last) {
      spans.add(TextSpan(text: raw.substring(last, m.start)));
    }
    final boldItalic = m.group(1);
    final bold = m.group(2);
    if (boldItalic != null) {
      spans.add(TextSpan(
        text: boldItalic,
        style: const TextStyle(fontWeight: FontWeight.w700, fontStyle: FontStyle.italic),
      ));
    } else if (bold != null) {
      spans.add(TextSpan(
        text: bold,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ));
    }
    last = m.end;
  }
  if (last < raw.length) {
    spans.add(TextSpan(text: raw.substring(last)));
  }
  return TextSpan(style: base, children: spans);
}

const List<_DisclaimerBlock> _blocks = [
  _DisclaimerBlock(
    '本說明所稱「**本軟體**」，指本專案發布的開源應用程式；「**本專案**」，指發布本軟體的開源專案；「**維護者**」，指實際承擔相應版本維護或發布工作的個人或組織；「**使用者**」，指安裝或使用本軟體的個人或組織。專案貢獻者不因提交程式碼、文件或其他貢獻，而當然對整個專案、其他主體的行為或第三方服務承擔責任。',
  ),
  _DisclaimerBlock(
    '本說明用於告知軟體功能、第三方服務風險及相關資料處理情況，**不替代**適用法律或專案倉庫根目錄 LICENSE 檔案中的 ***GNU GPLv3***。使用者依法及依授權條款享有的運行、複製、修改和分發權利，不因本說明受到額外限制。確認閱讀本說明不替代依法需要另行取得的個人資料處理同意，亦不排除或限制法律規定不得排除或限制的權利與責任。',
  ),
  _DisclaimerBlock('一、軟體性質與專案定位', heading: true),
  _DisclaimerBlock(
    '1. 本軟體是一款運行於使用者本地設備、可由使用者自行配置的內容閱讀與播放工具，提供網路存取、內容解析、閱讀排版、媒體播放與本地資料管理等技術功能。在適用法律允許的範圍內，本軟體依「現狀」提供；品質擔保與責任限制依本說明第六節、GNU GPLv3 及適用法律處理。',
  ),
  _DisclaimerBlock(
    '2. 本專案官方發布的軟體**預設不預置、不提供、不儲存、也不散布**任何第三方書籍、漫畫、音訊、影片內容、書源／訂閱源擴充、來源庫網址或內容源清單。維護者不透過本軟體營運、託管或向公眾分發第三方受版權保護的內容；軟體與第三方資源的技術相容，不表示本專案對該資源作任何推薦、認證或背書。',
  ),
  _DisclaimerBlock(
    '3. 本專案目前以非營利方式維護（開發與維護過程可能使用 AI 輔助工具）。維護者未授權任何第三方以本專案官方身分開展收費分發、售賣、代裝、引流或收費社群等活動；任何主體不得虛構專案授權或背書。上述專案定位不限制 GNU GPLv3 允許的合法用途及有償分發。維護者可根據實際條件調整、暫停或停止後續開發、維護與發布，不承諾持續更新或固定支援期限。',
  ),
  _DisclaimerBlock('二、書源、擴充與使用者行為', heading: true),
  _DisclaimerBlock(
    '1. 本軟體的網路閱讀與媒體存取能力，透過使用者自行匯入、建立或編輯的第三方書源、訂閱源或擴充腳本實現。使用者應自行決定是否載入及使用特定資源，並核實其來源、功能與安全性；**不受信任的腳本可能發起非預期的網路請求或存取相關資料**。本專案不對使用者自行匯入的第三方書源或腳本提供安全性、合法性、準確性或持續可用性的擔保。',
  ),
  _DisclaimerBlock(
    '2. 使用者透過書源或擴充存取第三方網站時，相關網路請求由使用者設備直接向目標服務發起。本軟體僅提供本地解析、排版與展示能力，本專案不因此託管、公開傳播或再分發第三方內容。搜尋結果、章節／媒體載入及可用性取決於目標服務與擴充實現，內容權利與授權範圍以實際權利人的合法授權為準。',
  ),
  _DisclaimerBlock(
    '3. 使用者應遵守所在司法管轄區的法律法規、網路安全要求及相關網站的服務條款與著作權規範，僅存取有權閱讀的內容並支持正版；若涉及成人或分級內容，請自行確認符合當地法規與年齡限制。**嚴禁利用本軟體從事侵犯智慧財產權、未經授權獲取資料、傳播非法內容或惡意軟體、干擾或破壞網路服務等違法違規行為。**',
  ),
  _DisclaimerBlock('三、第三方平台與社群邊界', heading: true),
  _DisclaimerBlock(
    '1. 任何由獨立第三方建立或維護的書源分享平台、網站、論壇或交流群組，均由相應第三方獨立營運，本專案不參與其製作、發布、營運或維護。技術相容或名稱引用不當然形成代理、合作、隸屬或背書關係；本專案亦不對上述平台提供內容審核、認證或品質保證。',
  ),
  _DisclaimerBlock(
    '2. 本專案的正式身分與發布資訊，僅以官方公開列明的倉庫及發布管道為準。第三方建立的社群、帳號或收費服務不因使用本專案名稱或圖示而獲得授權；未經授權不得以本專案官方身分進行宣傳、推廣或發布。',
  ),
  _DisclaimerBlock('四、隱私、權限、同步與資料安全', heading: true),
  _DisclaimerBlock(
    '1. 本軟體作為客戶端運行於使用者設備，本地閱讀、播放與管理資料皆保存於設備上。官方發布版本**不營運任何用於收集使用者閱讀資料的內容或同步伺服器**，不會自動向維護者上傳閱讀內容、已安裝書源清單或瀏覽歷史，亦不整合統計、當機分析或遙測元件。使用者主動提交的 Issue、日誌或其他回饋，由相應平台依其規則處理；**提交前請自行移除密碼、權杖（Token）與不必要的私人資訊。**',
  ),
  _DisclaimerBlock(
    '2. 本軟體的網路與檔案權限僅用於線上閱讀／播放、備份匯入匯出、WebDAV 同步、更新檢查及可選的第三方服務（如翻譯 API、模型下載）。上述請求由使用者設備直接發送至所設定的目標伺服器，接收方可能取得建立連線所需的 IP 位址、請求內容及該服務所需的帳號憑證或 Cookie；請求路徑亦受系統網路及代理設定影響。維護者不因提供 WebDAV 或翻譯設定介面而取得相關伺服器的管理權或資料存取權。',
  ),
  _DisclaimerBlock(
    '3. **可選服務提醒**：若本軟體提供翻譯、AI 輔助或模型下載等功能，預設不自動啟用。啟用後，待處理文本、提示詞或上下文將直接發送至使用者指定的服務商；停止使用不會自動刪除已發送至第三方的資料，相關權利請依該服務商機制行使。',
  ),
  _DisclaimerBlock(
    '4. **權限與備份風險**：通知權限僅用於下載完成與背景任務提醒，檔案權限僅用於匯入匯出與本地操作；拒絕可選權限僅會限制相關功能，不影響基礎使用。匯入、還原或同步可能覆蓋或變更本機及遠端資料，操作前請核對傳輸方向並妥善備份。**應用資料備份可能包含書源、收藏、歷史、Cookie、登入資訊及服務金鑰（部分金鑰可能以明文形式保存）**，請勿公開分享含私人資訊的備份檔；圖片或快取媒體通常需另行透過匯出功能備份。',
  ),
  _DisclaimerBlock(
    '5. 關閉同步或移除伺服器設定，不會自動刪除先前已上傳至第三方伺服器的副本。解除安裝軟體或清理本地資料將導致未備份內容遺失。',
  ),
  _DisclaimerBlock('五、智慧財產權與問題回饋', heading: true),
  _DisclaimerBlock(
    '1. 本專案尊重智慧財產權。若權利人認為本專案倉庫直接包含的程式碼或檔案侵害其合法權益，請透過官方公開管道提供相關檔案位置、具體問題說明及合理必要的權利依據。處理方式將依據具體材料、本專案實際控制範圍及適用法律確定；涉及身分證明等敏感材料時，請先確認非公開提交方式，避免直接張貼於公開 Issue 或評論區。',
  ),
  _DisclaimerBlock(
    '2. 對於由獨立第三方控制、且本專案未託管或管理的內容、書源、擴充及服務，本專案不具有直接刪除、修改或管理的權限，相關處置請求應直接向實際託管方或發布者提出。',
  ),
  _DisclaimerBlock(
    '3. 第三方網站內容、帳號問題、書源設定及具體作品可用性不在本專案常規技術支援範圍內。提供回饋管道不構成對所有問題提供免費支援、保證解決或在固定期限內修復的承諾。',
  ),
  _DisclaimerBlock('六、品質說明與責任限制', heading: true),
  _DisclaimerBlock(
    '1. 在適用法律允許的範圍內，除相關責任主體另有有效書面承諾外，本軟體依 **GNU GPLv3 第 15 條「按現狀」提供**，不附帶任何明示或默示擔保，包括適銷性、特定用途適用性及不侵權之擔保。',
  ),
  _DisclaimerBlock(
    '2. 在 **GNU GPLv3 第 16 條**及適用法律允許的範圍內，版權人及依授權條款修改或分發本軟體的主體，不對使用者因使用或無法使用本軟體造成的任何損害承擔賠償責任，包括一般性、特殊性、附帶性或後果性損失，以及資料遺失、資料失準或與其他軟體無法協同運行造成的損失。本條不排除或限制法律強制規定不得排除或限制的責任（例如因故意或重大過失造成之損害，或人身損害責任）。',
  ),
  _DisclaimerBlock(
    '3. 維護者不保證軟體始終準確、安全、完整、無缺陷、不中斷，亦不保證與第三方網站、書源、擴充、模型或服務持續相容。使用者應自行評估使用風險並保留必要備份。',
  ),
  _DisclaimerBlock('七、開源授權、修改版本與官方分發', heading: true),
  _DisclaimerBlock(
    '1. 本軟體依倉庫根目錄 LICENSE 檔案所載 ***GNU GPLv3*** 授權。任何基於本專案原始碼的修改、重新編譯、Fork、私有建置或自行簽名安裝包，皆不當然屬於本專案的官方發布或維護行為，本專案不對第三方修改版提供常規審核、技術支援或品質擔保。',
  ),
  _DisclaimerBlock(
    '2. 發布修改版本時，應依 GNU GPLv3 保留適用的版權、授權及無擔保聲明，提供顯著的修改說明與相關日期，並履行原始碼提供義務。對外標識與宣傳不得使人誤認該版本由本專案官方發布，亦不得未經授權聲稱獲得維護者背書。',
  ),
  _DisclaimerBlock(
    '3. 附帶預置書源、擴充庫或內容清單的安裝包，皆非本專案官方預設建置產物。從非官方管道取得安裝包時，請自行核對發布者與修改內容。',
  ),
  _DisclaimerBlock('八、傳播偏好與說明變更', heading: true),
  _DisclaimerBlock(
    '1. 本專案維護資源有限，不鼓勵在無關平台、評論區或社群進行大規模推廣、行銷或引流。此偏好不作為運行、複製、修改或分發軟體的附加授權條件，亦不限制依法作出的真實介紹、合理評論或 GNU GPLv3 允許的分發。',
  ),
  _DisclaimerBlock(
    '2. 本說明不修改、不限制 GNU GPLv3 授予的權利。若與授權條款衝突，以 LICENSE（GNU GPLv3）為準；若與法律強制規定衝突，以適用法律為準。',
  ),
  _DisclaimerBlock(
    '3. 維護者可隨版本迭代修訂本說明並公開更新內容。單純發布新版說明不會使新增授權或附加限制自動對使用者生效，亦不追溯改變使用者已依 GNU GPLv3 獲得的權利；第三方服務、書源或使用者配置所發生的變更，不由維護者保證預先通知。',
  ),
];
