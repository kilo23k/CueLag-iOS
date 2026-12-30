import Foundation

struct GlossaryPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let category: String
    let entries: String
}

enum GlossaryPresets {
    static let all: [GlossaryPreset] = [
        GlossaryPreset(
            id: "kpop-general",
            name: "通用追星用語",
            category: "通用",
            entries: """
            Weverse = Weverse
            Bubble = Bubble
            comeback / 컴백 = 回歸
            라이브 / 라방 = 直播
            앵콜 = 安可
            팬싸 / 팬사인회 = 簽售會
            응원봉 = 應援棒
            티저 = 預告
            음방 = 打歌節目
            직캠 = 直拍
            TMI = TMI
            OOTD = OOTD
            """
        ),
        GlossaryPreset(
            id: "nmixx",
            name: "NMIXX",
            category: "女團",
            entries: """
            NMIXX / 엔믹스 = NMIXX
            NSWER / 엔써 = NSWER（NMIXX 粉絲名，切勿誤聽成 ENGENE）
            Lily / 릴리 = Lily（莉莉）
            Haewon / 해원 / 오해원 = 海嫄
            Sullyoon / 설윤 / 설윤아 = 薛侖
            BAE / 배이 / 배진솔 = Bae（裴真率）
            Jiwoo / 지우 / 김지우 = 智友
            Kyujin / 규진 / 장규진 = 圭珍
            """
        ),
        GlossaryPreset(
            id: "itzy",
            name: "ITZY",
            category: "女團",
            entries: """
            ITZY / 있지 = ITZY
            MIDZY / 믿지 = MIDZY（ITZY 粉絲名）
            Yeji / 예지 / 황예지 = 禮志
            Lia / 리아 / 최지수 = Lia
            Ryujin / 류진 / 신류진 = 留眞
            Chaeryeong / 채령 / 이채령 = 彩領
            Yuna / 유나 / 신유나 = 有娜
            """
        ),
        GlossaryPreset(
            id: "aespa",
            name: "aespa",
            category: "女團",
            entries: """
            aespa / 에스파 = aespa
            MY / 마이 = MY（aespa 粉絲名）
            Karina / 카리나 / 유지민 = Karina
            Giselle / 지젤 / 김애리 = Giselle
            Winter / 윈터 / 김민정 = Winter
            Ningning / 닝닝 = 寧寧
            """
        ),
        GlossaryPreset(
            id: "ive",
            name: "IVE",
            category: "女團",
            entries: """
            IVE / 아이브 = IVE
            DIVE / 다이브 = DIVE（IVE 粉絲名）
            Yujin / 안유진 = 安俞真
            Gaeul / 가을 = 秋天
            Rei / 레이 = Rei
            Wonyoung / 장원영 = 張員瑛
            Liz / 리즈 = Liz
            Leeseo / 이서 = 李瑞
            """
        ),
        GlossaryPreset(
            id: "lesserafim",
            name: "LE SSERAFIM",
            category: "女團",
            entries: """
            LE SSERAFIM / 르세라핌 = LE SSERAFIM
            FEARNOT / 피어나 = FEARNOT（粉絲名）
            Sakura / 사쿠라 = 咲良
            Chaewon / 김채원 = 金采源
            Yunjin / 허윤진 = 許允眞
            Kazuha / 카즈하 = 一葉
            Eunchae / 홍은채 = 洪恩採
            """
        ),
        GlossaryPreset(
            id: "twice",
            name: "TWICE",
            category: "女團",
            entries: """
            TWICE / 트와이스 = TWICE
            ONCE / 원스 = ONCE（TWICE 粉絲名）
            나연 = 娜璉
            정연 = 定延
            모모 = Momo
            사나 = Sana
            지효 = 志效
            미나 = Mina
            다현 = 多賢
            채영 = 彩瑛
            쯔위 = 子瑜
            """
        ),
        GlossaryPreset(
            id: "newjeans",
            name: "NewJeans / NJZ",
            category: "女團",
            entries: """
            NewJeans / 뉴진스 / NJZ = NewJeans
            Bunnies / 버니즈 = Bunnies（粉絲名）
            민지 = Minji
            하니 = Hanni
            다니엘 = Danielle
            해린 = Haerin
            혜인 = Hyein
            """
        ),
        GlossaryPreset(
            id: "enhypen",
            name: "ENHYPEN",
            category: "男團",
            entries: """
            ENHYPEN / 엔하이픈 = ENHYPEN
            ENGENE / 엔진 = ENGENE（ENHYPEN 粉絲名）
            정원 = 禎元
            희승 = 羲承
            제이 = Jay
            제이크 = Jake
            성훈 = 成訓
            선우 = 善禹
            니키 = Ni-ki
            """
        ),
        GlossaryPreset(
            id: "seventeen",
            name: "SEVENTEEN",
            category: "男團",
            entries: """
            SEVENTEEN / 세븐틴 = SEVENTEEN
            CARAT / 캐럿 = 克拉（CARAT）
            에스쿱스 = S.Coups
            정한 = 淨漢
            조슈아 = Joshua
            준 = Jun
            호시 = Hoshi
            원우 = 圓佑
            우지 = Woozi
            디에잇 = The8
            민규 = 珉奎
            도겸 = DK
            승관 = 勝寛
            버논 = Vernon
            디노 = Dino
            """
        ),
        GlossaryPreset(
            id: "straykids",
            name: "Stray Kids",
            category: "男團",
            entries: """
            Stray Kids / 스트레이 키즈 / 스키즈 = Stray Kids
            STAY / 스테이 = STAY（粉絲名）
            방찬 = 方燦
            리노 = Lee Know
            창빈 = 彰彬
            현진 = 鉉辰
            한 = Han
            필릭스 = Felix
            승민 = 昇玟
            아이엔 = I.N
            """
        ),
        GlossaryPreset(
            id: "hololive",
            name: "hololive / FLOW GLOW",
            category: "VTuber",
            entries: """
            hololive / ホロライブ = hololive
            FLOW GLOW / フログロ = FLOW GLOW
            DEV_IS = DEV_IS
            綺々羅々ヴィヴィ / ヴィヴィ = 綺綺羅羅薇薇（Vivi）
            響咲リオナ = 響咲莉央娜
            虎金妃笑虎 = 虎金妃笑虎
            水宮枢 = 水宮樞
            輪堂千速 = 輪堂千速
            配信 = 直播
            スパチャ = SC（Super Chat）
            """
        )
    ]
}
