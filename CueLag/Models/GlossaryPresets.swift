import Foundation

enum GlossaryCategory: String, CaseIterable, Identifiable {
    case general = "通用"
    case girlGroups = "女團"
    case boyGroups = "男團"

    var id: String { rawValue }
}

struct GlossaryPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let category: GlossaryCategory
    let entries: String
}

enum GlossaryPresets {
    static func presets(in category: GlossaryCategory) -> [GlossaryPreset] {
        all.filter { $0.category == category }
    }

    static let all: [GlossaryPreset] = [
        // MARK: - 通用
        GlossaryPreset(
            id: "kpop-general",
            name: "通用追星用語",
            category: .general,
            entries: """
            Weverse / 위버스 = Weverse
            Bubble / 버블 = Bubble
            comeback / 컴백 = 回歸
            라이브 / 라방 / 위버스 라이브 = 直播
            앵콜 = 安可
            팬싸 / 팬사인회 = 簽售會
            응원봉 = 應援棒
            티저 = 預告
            음방 = 打歌節目
            직캠 = 直拍
            포카 / 포토카드 = 小卡
            본방사수 = 死守本放
            TMI = TMI
            OOTD = OOTD
            """
        ),

        // MARK: - 女團（13）
        GlossaryPreset(
            id: "nmixx",
            name: "NMIXX",
            category: .girlGroups,
            entries: """
            NMIXX / 엔믹스 = NMIXX
            NSWER / 엔써 = NSWER（NMIXX 粉絲名，切勿誤聽成 ENGENE）
            Lily / 릴리 = Lily（莉莉）
            Haewon / 해원 / 오해원 = 海嫄
            Sullyoon / 설윤 / 설윤아 = 薛侖
            BAE / 배이 / 배진솔 / 진솔 = Bae（裴真率）
            Jiwoo / 지우 / 김지우 = 智友
            Kyujin / 규진 / 장규진 = 圭珍
            """
        ),
        GlossaryPreset(
            id: "itzy",
            name: "ITZY",
            category: .girlGroups,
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
            category: .girlGroups,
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
            category: .girlGroups,
            entries: """
            IVE / 아이브 = IVE
            DIVE / 다이브 = DIVE（IVE 粉絲名）
            Yujin / 안유진 / 유진 = 安俞真
            Gaeul / 가을 = 秋天
            Rei / 레이 = Rei
            Wonyoung / 장원영 / 원영 = 張員瑛
            Liz / 리즈 / 김지원 = Liz
            Leeseo / 이서 = 李瑞
            """
        ),
        GlossaryPreset(
            id: "lesserafim",
            name: "LE SSERAFIM",
            category: .girlGroups,
            entries: """
            LE SSERAFIM / 르세라핌 = LE SSERAFIM
            FEARNOT / 피어나 = FEARNOT（粉絲名）
            Sakura / 사쿠라 / 꾸라 = 咲良
            Chaewon / 김채원 / 채원 = 金采源
            Yunjin / 허윤진 / 윤진 = 許允眞
            Kazuha / 카즈하 / 즈하 = 一葉
            Eunchae / 홍은채 / 은채 = 洪恩採
            """
        ),
        GlossaryPreset(
            id: "twice",
            name: "TWICE",
            category: .girlGroups,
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
            category: .girlGroups,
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
            id: "idle",
            name: "i-dle / (G)I-DLE",
            category: .girlGroups,
            entries: """
            i-dle / (G)I-DLE / 아이들 / 여자아이들 = i-dle
            NEVERLAND / 네버랜드 / 네버버 = NEVERLAND（粉絲名）
            Miyeon / 미연 / 조미연 = 薇娟
            Minnie / 민니 = Minnie
            Soyeon / 소연 / 전소연 = 小娟
            Yuqi / 우기 / 송우기 = 雨琦
            Shuhua / 슈화 / 예슈화 = 舒華
            """
        ),
        GlossaryPreset(
            id: "illit",
            name: "ILLIT",
            category: .girlGroups,
            entries: """
            ILLIT / 아일릿 = ILLIT
            GLLIT / 글릿 = GLLIT（ILLIT 粉絲名）
            Yunah / 윤아 / 노윤아 = Yunah（玧我）
            Minju / 민주 / 박민주 = Minju（慜柱）
            Moka / 모카 = Moka
            Wonhee / 원희 / 이원희 = Wonhee（沅禧）
            Iroha / 이로하 / 로하 = Iroha
            """
        ),
        GlossaryPreset(
            id: "babymonster",
            name: "BABYMONSTER",
            category: .girlGroups,
            entries: """
            BABYMONSTER / 베이비몬스터 / 베몬 = BABYMONSTER
            MONSTIEZ / 몬스티즈 = MONSTIEZ（粉絲名）
            Ruka / 루카 = Ruka
            Pharita / 파리타 = Pharita
            Asa / 아사 = Asa
            Ahyeon / 아현 / 정아현 = Ahyeon（雅譞）
            Rami / 라미 / 신하람 = Rami
            Rora / 로라 / 이다인 = Rora
            Chiquita / 치키타 = Chiquita
            """
        ),
        GlossaryPreset(
            id: "blackpink",
            name: "BLACKPINK",
            category: .girlGroups,
            entries: """
            BLACKPINK / 블랙핑크 / 블핑 = BLACKPINK
            BLINK / 블링크 = BLINK（粉絲名）
            Jisoo / 지수 / 김지수 = Jisoo
            Jennie / 제니 / 김제니 = Jennie
            Rosé / Rose / 로제 / 박채영 = Rosé
            Lisa / 리사 = Lisa
            """
        ),
        GlossaryPreset(
            id: "redvelvet",
            name: "Red Velvet",
            category: .girlGroups,
            entries: """
            Red Velvet / 레드벨벳 / 레벨 = Red Velvet
            ReVeluv / 레베럽 / 러비 = ReVeluv（粉絲名）
            Irene / 아이린 / 배주현 = Irene
            Seulgi / 슬기 / 강슬기 = Seulgi（瑟琪）
            Wendy / 웬디 / 손승완 = Wendy
            Joy / 조이 / 박수영 = Joy
            Yeri / 예리 / 김예림 = Yeri
            """
        ),
        GlossaryPreset(
            id: "kissoflife",
            name: "KISS OF LIFE",
            category: .girlGroups,
            entries: """
            KISS OF LIFE / 키스 오브 라이프 / 키오프 = KISS OF LIFE
            KISSY / 키씨 = KISSY（粉絲名）
            Julie / 쥴리 / 한줄리 = Julie
            Natty / 나띠 = Natty
            Belle / 벨 / 심혜원 = Belle
            Haneul / 하늘 / 이하늘 = Haneul（天空）
            """
        ),

        // MARK: - 男團（7）
        GlossaryPreset(
            id: "enhypen",
            name: "ENHYPEN",
            category: .boyGroups,
            entries: """
            ENHYPEN / 엔하이픈 = ENHYPEN
            ENGENE / 엔진 = ENGENE（ENHYPEN 粉絲名）
            정원 / 양정원 = 禎元
            희승 / 이희승 = 羲承
            제이 / 박종성 = Jay
            제이크 / 심재윤 = Jake
            성훈 / 박성훈 = 成訓
            선우 / 김선우 = 善禹
            니키 = Ni-ki
            """
        ),
        GlossaryPreset(
            id: "seventeen",
            name: "SEVENTEEN",
            category: .boyGroups,
            entries: """
            SEVENTEEN / 세븐틴 = SEVENTEEN
            CARAT / 캐럿 = 克拉（CARAT）
            에스쿱스 / 승철 = S.Coups
            정한 = 淨漢
            조슈아 / 슈아 = Joshua
            준 = Jun
            호시 / 순영 = Hoshi
            원우 = 圓佑
            우지 / 지훈 = Woozi
            디에잇 / 명호 = The8
            민규 = 珉奎
            도겸 / 석민 = DK
            승관 = 勝寛
            버논 = Vernon
            디노 / 찬 = Dino
            """
        ),
        GlossaryPreset(
            id: "straykids",
            name: "Stray Kids",
            category: .boyGroups,
            entries: """
            Stray Kids / 스트레이 키즈 / 스키즈 = Stray Kids
            STAY / 스테이 = STAY（粉絲名）
            방찬 = 方燦
            리노 / 민호 = Lee Know
            창빈 = 彰彬
            현진 = 鉉辰
            한 / 지성 = Han
            필릭스 / 용복 = Felix
            승민 = 昇玟
            아이엔 / 정인 = I.N
            """
        ),
        GlossaryPreset(
            id: "bts",
            name: "BTS",
            category: .boyGroups,
            entries: """
            BTS / 방탄소년단 / 방탄 = BTS
            ARMY / 아미 = ARMY（粉絲名）
            RM / 남준 / 김남준 = RM（南俊）
            Jin / 진 / 석진 / 김석진 = Jin（碩珍）
            SUGA / 슈가 / 윤기 / 민윤기 = SUGA（玧其）
            j-hope / 제이홉 / 호석 / 호비 = j-hope（號錫）
            Jimin / 지민 / 박지민 = Jimin（智旻）
            V / 뷔 / 태형 / 김태형 = V（泰亨）
            Jungkook / 정국 / 전정국 = Jungkook（柾國）
            """
        ),
        GlossaryPreset(
            id: "txt",
            name: "TXT",
            category: .boyGroups,
            entries: """
            TXT / TOMORROW X TOGETHER / 투바투 / 투모로우바이투게더 = TXT
            MOA / 모아 = MOA（TXT 粉絲名）
            Soobin / 수빈 / 최수빈 = 秀彬
            Yeonjun / 연준 / 최연준 = 然竣
            Beomgyu / 범규 / 최범규 = 杋圭
            Taehyun / 태현 / 강태현 = 太顯
            Hueningkai / 휴닝카이 / 카이 = 休寧凱
            """
        ),
        GlossaryPreset(
            id: "riize",
            name: "RIIZE",
            category: .boyGroups,
            entries: """
            RIIZE / 라이즈 = RIIZE
            BRIIZE / 브리즈 = BRIIZE（RIIZE 粉絲名）
            Shotaro / 쇼타로 / 타로 = Shotaro（將太郎）
            Eunseok / 은석 / 송은석 = 銀碩
            Sungchan / 성찬 / 정성찬 = 成燦
            Wonbin / 원빈 / 박원빈 = 元彬
            Sohee / 소희 / 이소희 = 炤熙
            Anton / 앤톤 / 찬영 / 이찬영 = Anton（燦榮）
            """
        ),
        GlossaryPreset(
            id: "zerobaseone",
            name: "ZEROBASEONE",
            category: .boyGroups,
            entries: """
            ZEROBASEONE / 제로베이스원 / 제베원 / ZB1 = ZEROBASEONE
            ZEROSE / 제로즈 = ZEROSE（粉絲名）
            Sung Hanbin / 성한빈 / 한빈 = 成韓彬
            Kim Jiwoong / 김지웅 / 지웅 = 金地雄
            Seok Matthew / 석매튜 / 매튜 = 石馬修
            Kim Taerae / 김태래 / 태래 = 金太來
            Park Gunwook / 박건욱 / 건욱 = 朴乾旭
            Zhang Hao / 장하오 / 하오 = 章昊
            Ricky / 리키 = Ricky
            Kim Gyuvin / 김규빈 / 규빈 = 金奎彬
            Han Yujin / 한유진 / 유진 = 韓維辰
            """
        )
    ]
}
