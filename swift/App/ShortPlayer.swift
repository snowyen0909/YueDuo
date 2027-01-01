import AVFoundation
import SwiftUI

/// 短劇模式：整個螢幕播，上下滑換集，選集從下面拉出來
struct ShortScreen: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject var m: MediaModel
  let full: () -> Void
  @State private var drag: CGFloat = 0
  /// 1 上下換集，2 左右調進度
  @State private var way = 0
  @State private var from = 0.0
  @State private var target: Double?
  @State private var fast = false
  @State private var list = false
  @State private var more = false
  private let w = RGB.white

  var body: some View {
    GeometryReader { g in
      let safe = g.safeAreaInsets, all = g.size.height + safe.top + safe.bottom, h = list ? all * 0.36 : all
      ZStack(alignment: .top) {
        Color.black
        pages(CGSize(width: g.size.width, height: h)).frame(height: h)
        if !list {
          chrome(safe).transition(.opacity)
        }
        if list {
          VStack(spacing: 0) {
            Color.clear.contentShape(Rectangle()).frame(height: h).onTapGesture { show(false) }
            ShortEpisodes(m: m) { show(false) }.padding(.bottom, safe.bottom).background(cs.bg.color).clipShape(UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20))
          }.transition(.move(edge: .bottom))
        }
      }.ignoresSafeArea()
    }.background(Color.black.ignoresSafeArea()).persistentSystemOverlays(.hidden)
      #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Smoke.menu)) { n in if n.object as? Int == 8 { show(true) } }
      #endif
      .onAppear {
        Nav.onSwipe {
          m.close()
          askAddToShelf(m.book)
        }
      }
  }
  private func show(_ on: Bool) { withAnimation(.easeOut(duration: 0.25)) { list = on } }

  // MARK: 畫面

  private func pages(_ z: CGSize) -> some View {
    let i = m.index, l = [i - 1, i, i + 1].filter { $0 == i || m.chapters.indices.contains($0) }
    return ZStack {
      ForEach(l, id: \.self) { k in
        page(k).frame(width: z.width, height: z.height).offset(y: CGFloat(k - i) * z.height + drag)
      }
      Color.clear.contentShape(Rectangle()).gesture(gestures(z))
      if m.loading || m.buffering { Spinner().allowsHitTesting(false) }
      if let e = m.error, !m.loading {
        VStack(spacing: 10) {
          Text(e).fs(13).fg(w.alpha(0.75)).multilineTextAlignment(.center)
          HStack {
            Button(tr("重試")) { m.play(i, resume: true) }
            Button(tr("詳細資訊")) { showDetail(m) }
          }.buttonStyle(FilledStyle(kind: .text))
        }.padding(40)
      } else if !m.playing, !m.loading, !m.buffering { Icon("play_arrow_rounded", 72).fg(w.alpha(0.75)).allowsHitTesting(false) }
      if fast { bubble("2.0x 倍速播放中").frame(maxHeight: .infinity, alignment: .top).padding(.top, 110) }
      if let t = target { bubble("\(clockText(t)) / \(clockText(m.duration))") }
    }.clipped().animation(.easeOut(duration: 0.26), value: i)
  }
  @ViewBuilder private func page(_ k: Int) -> some View {
    ZStack {
      Color.black
      if k == m.index { VideoLayer(player: m.player, fit: m.portrait ? 1 : 0) } else if let a = m.ahead, a.index == k {
        VideoLayer(player: a.player, fit: m.portrait ? 1 : 0)
      } else if let b = m.behind, b.index == k { VideoLayer(player: b.player, fit: m.portrait ? 1 : 0) } else { BookCover(book: m.book, width: 120, radius: 10).opacity(0.5) }
    }
  }
  private func bubble(_ s: String) -> some View { Text(tr(s)).fs(14, .semibold).fg(w).padding(.horizontal, 16).padding(.vertical, 8).background(.black.opacity(0.7), in: Capsule()).allowsHitTesting(false) }

  // MARK: 手勢

  /// 上下換集、左右調進度、點一下暫停、按住兩倍速
  private func gestures(_ z: CGSize) -> some Gesture {
    let d = DragGesture(minimumDistance: 12).onChanged { v in
      if fast { return }
      let x = v.translation.width, y = v.translation.height
      if way == 0 {
        way = abs(y) > abs(x) ? 1 : m.duration > 0 ? 2 : 0
        from = m.position
      }
      if way == 1 {
        let edge = y > 0 ? m.index == 0 : m.index + 1 >= m.chapters.count
        drag = edge ? y * 0.25 : y
      } else if way == 2 { target = min(max(from + Double(x / max(z.width, 200)) * min(120, max(40, m.duration * 0.5)), 0), m.duration) }
    }.onEnded { v in
      if way == 1 {
        let p = v.predictedEndTranslation.height, go = p < -z.height * 0.28 ? 1 : p > z.height * 0.28 ? -1 : 0, n = m.index + go
        if go != 0, m.chapters.indices.contains(n) { jump(n) } else {
          if go == 1 { app.show("已經是最後一集") }
          withAnimation(.easeOut(duration: 0.22)) { drag = 0 }
        }
      } else if let t = target { m.seek(t) }
      target = nil
      way = 0
    }
    let hold = LongPressGesture(minimumDuration: 0.4).sequenced(before: DragGesture(minimumDistance: 0)).onChanged { v in
      if case .second(true, _) = v, !fast, way == 0, m.duration > 0 {
        fast = true
        m.hold(true)
      }
    }.onEnded { _ in
      if fast { m.hold(false) }
      fast = false
    }
    return d.simultaneously(with: hold).simultaneously(with: TapGesture().onEnded { m.toggle() })
  }
  private func jump(_ n: Int) {
    withAnimation(.easeOut(duration: 0.26)) {
      drag = 0
      m.play(n)
    }
  }

  // MARK: 文字與按鈕

  private func chrome(_ safe: EdgeInsets) -> some View {
    let b = m.book, on = app.books.contains { $0.id == b.id }, l = m.chapters, i = m.index
    return VStack(spacing: 0) {
      HStack(spacing: 0) {
        IconButton("arrow_back_ios_new", "返回", size: 20, color: w) {
          m.close()
          closeReader(b)
        }
        Text(l.indices.contains(i) ? l[i].title : "").fs(16, .semibold).fg(w).lineLimit(1)
        Spacer()
        Menu {
          Button(tr("一般播放頁")) { m.setShort(false) }
          if !m.web { Button(tr("換源")) { ChangeSourceView.show(b) { m.change($0) } } }
          Button(tr("詳細資訊")) { showDetail(m) }
        } label: { Icon("more_vert").fg(w).frame(width: 44, height: 44).contentShape(Rectangle()) }
      }.padding(.horizontal, 6).padding(.top, max(safe.top, 12))
      Spacer()
      HStack(alignment: .bottom, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text(b.name).fs(16, .bold).fg(w).lineLimit(2)
          if !b.intro.trimmed.isEmpty {
            Text(b.intro.trimmed).fs(13).fg(w.alpha(0.8)).lineSpacing(3).lineLimit(more ? 9 : 2).onTapGesture { withAnimation { more.toggle() } }
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        VStack(spacing: 18) {
          if !m.web { side(on ? "star" : "star_border", on ? "已追" : "追劇", on ? CS.amber : w) { m.shelf() } }
          Menu { ForEach([0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { s in Button((m.speed == s ? "✓ " : "") + "\(s)x") { m.speed = s } } } label: { mark("speed", m.speed == 1 ? "倍速" : "\(m.speed)x", w) }
          if !m.portrait { side("fullscreen", "全螢幕", w, full) }
        }
      }.padding(.horizontal, 16).padding(.bottom, 10)
      YDSlider(value: Binding(get: { target ?? m.position }, set: { target = $0 }), range: 0...max(m.duration, 1)) {
        if let t = target { m.seek(t) }
        target = nil
      }.disabled(m.duration <= 0).padding(.horizontal, 10)
      if l.count > 1 {
        Button { show(true) } label: {
          HStack {
            Text(tr("選集・共 \(l.count) 集")).fs(14, .semibold)
            Spacer()
            Icon("expand_less", 22)
          }.fg(w).padding(.horizontal, 16).frame(height: 44).background(w.alpha(0.14).color, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).padding(.horizontal, 16).padding(.top, 4)
      }
    }
    .padding(.bottom, max(safe.bottom, 14))
    .background(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 300).allowsHitTesting(false) }
  }
  private func mark(_ i: String, _ t: String, _ c: RGB) -> some View {
    VStack(spacing: 3) {
      Icon(i, 30).fg(c)
      Text(tr(t)).fs(11.5).fg(w)
    }.frame(width: 52).shadow(color: .black.opacity(0.4), radius: 3).contentShape(Rectangle())
  }
  private func side(_ i: String, _ t: String, _ c: RGB, _ f: @escaping () -> Void) -> some View { Button(action: f) { mark(i, t, c) }.buttonStyle(.plain) }
}

/// 選集：數字格子，30 集一組
private struct ShortEpisodes: View {
  @Environment(\.cs) private var cs
  @ObservedObject var m: MediaModel
  let close: () -> Void
  @State private var part = 0

  var body: some View {
    let l = m.chapters, parts = (l.count + 29) / 30
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        BookCover(book: m.book, width: 40, radius: 6)
        VStack(alignment: .leading, spacing: 3) {
          Text(m.book.name).fs(16, .bold).lineLimit(1)
          Text(tr("共 \(l.count) 集")).fs(12.5).fg(cs.soft)
        }
        Spacer()
        IconButton("close", "關閉", size: 22, tap: close)
      }.padding(EdgeInsets(top: 14, leading: 16, bottom: 10, trailing: 8))
      if parts > 1 {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) { ForEach(0..<parts, id: \.self) { p in Chip(text: "\(p * 30 + 1)–\(min(p * 30 + 30, l.count))", on: p == part) { part = p } } }.padding(.horizontal, 16).padding(.vertical, 1)
        }.padding(.bottom, 10)
      }
      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
          ForEach(part * 30..<max(part * 30, min(part * 30 + 30, l.count)), id: \.self) { i in
            let on = i == m.index
            Button {
              if !on { m.play(i) }
              close()
            } label: {
              Text("\(i + 1)").fs(15, on ? .bold : .medium).fg(on ? cs.accent : cs.ink).frame(maxWidth: .infinity).frame(height: 48).background((on ? cs.tint : cs.card).color, in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).accessibilityLabel(l[i].title)
          }
        }.padding(EdgeInsets(top: 0, leading: 16, bottom: 20, trailing: 16))
      }
    }.onAppear { part = m.index / 30 }
  }
}
