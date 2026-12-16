const sections = [
  {
    title: '1. はじめに',
    content: (
      <p>
        本プライバシーポリシーは、BiteLog（以下「本アプリ」）をご利用いただく際の、
        お客様の情報の取り扱いについて説明するものです。
        本アプリをご利用いただくことで、本ポリシーの内容にご同意いただいたものとみなします。
      </p>
    ),
  },
  {
    title: '2. 収集する情報',
    content: (
      <>
        <h3 className="text-sm font-semibold text-fg-subtle mt-4 mb-2">2.1 アカウント情報</h3>
        <p className="mb-3">
          本アプリは、Apple Sign-In または Google Sign-In を通じてアカウント認証を行います。
          認証時に以下の情報を取得します：
        </p>
        <ul className="list-disc ml-5 space-y-1">
          <li>ユーザーID（Apple または Google が発行する一意の識別子）</li>
          <li>メールアドレス（Apple Sign-In では非公開リレーアドレスの場合あり）</li>
        </ul>

        <h3 className="text-sm font-semibold text-fg-subtle mt-5 mb-2">2.2 食事・栄養データ</h3>
        <p className="mb-3">お客様がアプリに入力した以下のデータを収集・保存します：</p>
        <ul className="list-disc ml-5 space-y-1">
          <li>食事記録（日付、食事タイプ、食品名、摂取量、栄養成分）</li>
          <li>食品マスターデータ（ブランド名、商品名、栄養成分情報）</li>
          <li>栄養目標（目標タンパク質・脂質・炭水化物・食物繊維量）</li>
        </ul>

        <h3 className="text-sm font-semibold text-fg-subtle mt-5 mb-2">2.3 体組成データ</h3>
        <p className="mb-3">
          体重、体脂肪率、除脂肪量など、体組成の測定値を保存します。
          CSV から取り込んだ値、手で入力した値、
          ヘルスケアから取り込んだ値のいずれも、同じ体組成のデータとして扱います。
        </p>

        <h3 className="text-sm font-semibold text-fg-subtle mt-5 mb-2">2.4 ヘルスケアのデータ</h3>
        <p className="mb-3">
          ヘルスケアの読み取りと書き込みは、プロフィールの「ヘルスケア」で項目ごとにオンにしたときだけ動きます。
          オンにすると、iOS が読み取りや書き込みの許可をお尋ねします。
        </p>
        <p className="mb-3">
          体組成をオンにして許可した場合に、本アプリは次の3つを読み取ります：
        </p>
        <ul className="list-disc ml-5 space-y-1">
          <li>体重</li>
          <li>体脂肪率</li>
          <li>除脂肪量</li>
        </ul>
        <p className="mt-3">
          読み取るのは、InBody のアプリがヘルスケアに記録した値だけです。
          ほかのアプリや手入力の値は取り込みません。
          読み取った値は、お客様の体組成のデータとして Cloudflare のサーバーに保存されます。
        </p>
        <p className="mt-3">
          消費カロリーをオンにして許可した場合は、安静時消費エネルギーとアクティブエネルギーを読み取り、
          摂取カロリーと並べて表示します。
          これらの値は端末の中だけで使い、サーバーには送りません。
        </p>
        <p className="mt-3">
          食事の栄養をオンにして許可した場合は、記録した食事のカロリーと栄養素の量を、
          食品名、日付、時刻と一緒にヘルスケアへ書き込みます。
          書き込むのはオンにした日からの記録で、「過去の記録も書き込む」を選ぶと過去の記録も書き込みます。
          本アプリで記録を直したり消したりすると、ヘルスケアに書き込んだ値も同じように変わります。
          書き込んだ値の確認のために、本アプリが書いた値だけを読み返します。
          ヘルスケアに書き込んだ値は Apple のヘルスケアの中で管理され、
          お客様がヘルスケアの読み取りを許可したほかのアプリからも読めるようになります。
        </p>
        <p className="mt-3">
          ヘルスケアから読み取った値は、広告やマーケティングには使いません。
          広告配信のために Google AdMob へ渡すこともありません。
          第三者に提供することもありません。
        </p>

        <h3 className="text-sm font-semibold text-fg-subtle mt-5 mb-2">2.5 写真・画像</h3>
        <p className="mb-3">
          AI食品分析機能をご利用の際、カメラで撮影した写真またはフォトライブラリから
          選択した画像を取得します。これらの画像は栄養素分析の目的でサーバーに送信されます。
          画像データは分析処理後、サーバーには保存されません。
        </p>

        <h3 className="text-sm font-semibold text-fg-subtle mt-5 mb-2">2.6 その他の情報</h3>
        <ul className="list-disc ml-5 space-y-1">
          <li>言語設定（日本語・英語・システム設定に従う）</li>
          <li>アプリの使用状況データ（広告配信のため Google AdMob が収集）</li>
          <li>サーバーへのアクセスの記録。IP アドレス、URL、日時、処理にかかった時間を、障害や性能の調査のために Cloudflare に7日間保存します</li>
        </ul>
      </>
    ),
  },
  {
    title: '3. アカウント認証',
    content: (
      <p>
        本アプリは Apple Sign-In および Google Sign-In を認証手段として使用します。
        ログイン後に発行される認証トークン（JWT）は、お客様のデバイスの
        iOS Keychain に暗号化した状態で保存されます。
        トークンは定期的に自動更新され、ログアウト時に削除されます。
      </p>
    ),
  },
  {
    title: '4. データの保存場所',
    content: (
      <p>
        お客様の食事記録・食品マスター・栄養目標・体組成のデータは、
        Cloudflare Workers を基盤とするクラウドサーバーに保存されます。
        通信はすべて HTTPS により暗号化されています。
        認証トークンはサーバーには保存されず、デバイスの Keychain のみに保存されます。
      </p>
    ),
  },
  {
    title: '5. AI 食品画像分析',
    content: (
      <>
        <p className="mb-3">
          本アプリは、食事写真から栄養素を自動推定する AI 分析機能を提供しています。
          この機能をご利用の際は以下の点をご了承ください：
        </p>
        <ul className="list-disc ml-5 space-y-1">
          <li>カメラおよびフォトライブラリへのアクセスを許可していただく必要があります</li>
          <li>選択・撮影した画像は分析のためサーバーに送信されます</li>
          <li>公式の栄養成分を調べるときは、入力したお店・商品名で Web 検索します</li>
          <li>画像データは分析処理後にサーバーから削除されます</li>
          <li>AI の分析結果はあくまで参考値であり、正確性を保証するものではありません</li>
        </ul>
      </>
    ),
  },
  {
    title: '6. AI アシスタントとの連携',
    content: (
      <>
        <p className="mb-3">
          お客様が Claude などの AI アシスタントに本アプリをつないだ場合、その AI アシスタントは、
          お客様が会話で頼んだ操作のために本アプリのデータを読み書きします。
          つなぐときは、本アプリのログイン画面で Apple か Google でサインインし、「見るだけ」か「記録もする」を選びます。
        </p>
        <p className="mb-2">「見るだけ」を選んだ場合、AI アシスタントが読めるのは次のデータです：</p>
        <ul className="list-disc ml-5 space-y-1 mb-3">
          <li>食事記録と、食事ごと・1日ごとの栄養の合計</li>
          <li>栄養目標と、目標までの残り</li>
          <li>食品の検索結果</li>
          <li>日ごとの栄養の合計と体組成の平均</li>
          <li>体組成の計測値</li>
        </ul>
        <p className="mb-2">「記録もする」を選んだ場合は、加えて次の操作ができます：</p>
        <ul className="list-disc ml-5 space-y-1 mb-3">
          <li>登録済みの食品で食事を記録する</li>
          <li>食事の記録を1件消す</li>
        </ul>
        <p className="mb-3">
          AI アシスタントから食品を新しく登録したり、栄養目標を変えたり、データをまとめて消したりすることはできません。
        </p>
        <p className="mb-3">
          AI アシスタントに渡したデータは、その AI アシスタントの提供者のプライバシーポリシーに従って扱われます。
          Claude の場合は Anthropic のプライバシーポリシーです。
        </p>
        <p className="mb-3">
          つないだ AI アシスタントは、Web 管理画面の「AI ACCESS」か、AI アシスタント側の設定でいつでも外せます。
          外すと、本アプリはその AI アシスタントからの読み書きを受け付けなくなります。
        </p>
        <p>
          連携のために本アプリが保存するのは、どのアカウントがどの AI アシスタントに何を許したかと、そのための認証情報だけです。
          認証情報はハッシュにして Cloudflare に保存します。会話の内容は受け取りません。
        </p>
      </>
    ),
  },
  {
    title: '7. 広告・トラッキング',
    content: (
      <>
        <p className="mb-3">
          本アプリは Google Mobile Ads（AdMob）を使用してバナー広告を表示しています。
          よりお客様に適した広告を表示するため、初回起動時に
          App Tracking Transparency（ATT）の許可をリクエストします。
          許可・拒否はいつでも iOS の設定アプリから変更できます。
        </p>
        <p>
          AdMob によるデータ収集および利用については、{' '}
          <a
            href="https://policies.google.com/privacy"
            target="_blank"
            rel="noopener noreferrer"
            className="text-neon-cyan hover:underline"
          >
            Google のプライバシーポリシー
          </a>{' '}
          をご参照ください。
        </p>
      </>
    ),
  },
  {
    title: '8. データの利用目的',
    content: (
      <>
        <p className="mb-3">収集したデータは以下の目的でのみ使用します：</p>
        <ul className="list-disc ml-5 space-y-1">
          <li>食事記録・栄養管理機能の提供</li>
          <li>体組成の記録・表示</li>
          <li>お客様が選んだ場合の、ヘルスケアへの栄養の書き込み</li>
          <li>AI 食品画像分析の実行</li>
          <li>お客様がつないだ AI アシスタントからの読み書きへの応答</li>
          <li>ユーザーアカウントの認証・セッション管理</li>
          <li>アプリの改善・新機能の開発</li>
          <li>関連性の高い広告の配信（Google AdMob）</li>
          <li>法的義務への対応</li>
        </ul>
      </>
    ),
  },
  {
    title: '9. 第三者へのデータ提供',
    content: (
      <>
        <p className="mb-3">お客様の情報を以下の第三者と共有する場合があります：</p>
        <ul className="list-disc ml-5 space-y-1">
          <li><strong className="text-fg-subtle">Google</strong> — AdMob による広告配信、Google Sign-In による認証</li>
          <li><strong className="text-fg-subtle">Apple</strong> — Apple Sign-In による認証</li>
          <li><strong className="text-fg-subtle">Cloudflare</strong> — サーバーインフラ（データ保存・API 処理）</li>
          <li><strong className="text-fg-subtle">お客様がつないだ AI アシスタントの提供者</strong> — Claude の場合は Anthropic。お客様が会話で頼んだ操作に要るデータだけを渡します</li>
          <li><strong className="text-fg-subtle">法令・行政機関</strong> — 法的義務に基づき必要と判断される場合</li>
        </ul>
        <p className="mt-3">上記以外の第三者にお客様のデータを販売・提供することはありません。</p>
      </>
    ),
  },
  {
    title: '10. お客様の権利',
    content: (
      <>
        <p className="mb-3">お客様は以下の操作をいつでも行うことができます：</p>
        <ul className="list-disc ml-5 space-y-2">
          <li>
            <strong className="text-fg-subtle">データの削除</strong> —
            プロフィールの「データ管理」から「すべてのデータを削除」を実行することで、
            サーバー上の全データを削除できます（この操作は取り消しできません）
          </li>
          <li>
            <strong className="text-fg-subtle">データのエクスポート</strong> —
            プロフィールの「CSV エクスポート」から全食事記録を CSV 形式でダウンロードできます
          </li>
          <li>
            <strong className="text-fg-subtle">ヘルスケアの読み取りの停止</strong> —
            プロフィールの「ヘルスケア」でオフにすると、読み取りを止められます。
            iOS の設定アプリのヘルスケアから、本アプリの読み取りの許可を外すこともできます。
            取り込み済みの体組成は、上の「すべてのデータを削除」で消せます
          </li>
          <li>
            <strong className="text-fg-subtle">ヘルスケアへの書き込みの停止と削除</strong> —
            プロフィールの「ヘルスケア」で食事の栄養をオフにすると、書き込みを止められます。
            そのときに、書き込んだ値をヘルスケアに残すか消すかを選べます
          </li>
          <li>
            <strong className="text-fg-subtle">AI アシスタントとの連携の解除</strong> —
            Web 管理画面の「AI ACCESS」か、AI アシスタント側の設定で、いつでも外せます
          </li>
          <li>
            <strong className="text-fg-subtle">広告トラッキングの制限</strong> —
            iOS の設定アプリから ATT の許可をいつでも変更できます
          </li>
          <li>
            <strong className="text-fg-subtle">ログアウト</strong> —
            プロフィールからサインアウトすると、デバイス上の認証トークンが削除されます
          </li>
        </ul>
      </>
    ),
  },
  {
    title: '11. セキュリティ',
    content: (
      <>
        <p className="mb-3">お客様のデータを保護するため、以下の対策を実施しています：</p>
        <ul className="list-disc ml-5 space-y-1">
          <li>すべての通信における HTTPS 暗号化</li>
          <li>認証トークンの iOS Keychain への暗号化保存</li>
          <li>JWT によるアクセス制御</li>
        </ul>
        <p className="mt-3">ただし、インターネット上での完全なセキュリティを保証することはできません。</p>
      </>
    ),
  },
  {
    title: '12. 子どものプライバシー',
    content: (
      <p>
        本アプリは13歳未満の子どもからの個人情報を意図的に収集しません。
        13歳未満の方のご利用は保護者の同意を得た上でお願いします。
      </p>
    ),
  },
  {
    title: '13. ポリシーの変更',
    content: (
      <p>
        本プライバシーポリシーは変更される場合があります。
        重要な変更がある場合は、アプリ内または本ページで通知します。
        最終更新日は本ページ上部に記載しています。
      </p>
    ),
  },
  {
    title: '14. お問い合わせ',
    content: (
      <p>
        本プライバシーポリシーに関するご質問・ご要望は、{' '}
        <a
          href="https://github.com/watahiki606/BiteLog/issues"
          target="_blank"
          rel="noopener noreferrer"
          className="text-neon-cyan hover:underline"
        >
          GitHub の Issues ページ
        </a>{' '}
        からお問い合わせください。
      </p>
    ),
  },
]

export default function Privacy() {
  return (
    <div className="px-6 py-16">
      <div className="mx-auto max-w-3xl">
        <div className="mb-10">
          <p className="text-xs tracking-widest text-neon-green mb-2">&gt; LEGAL_DOC</p>
          <h1 className="text-3xl font-bold text-neon-cyan text-glow-cyan mb-3">
            プライバシーポリシー
          </h1>
          <p className="text-xs text-fg-muted">最終更新日：2026年12月16日</p>
        </div>

        <div className="space-y-8">
          {sections.map((s) => (
            <section key={s.title} className="border-l-2 border-border-dim pl-6">
              <h2 className="text-base font-semibold text-neon-cyan mb-3">{s.title}</h2>
              <div className="text-xs text-fg-muted leading-relaxed space-y-2">{s.content}</div>
            </section>
          ))}
        </div>
      </div>
    </div>
  )
}
