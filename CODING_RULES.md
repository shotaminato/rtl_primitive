# コーディングルール

このリポジトリの SystemVerilog 記述に適用するルールです。

## 1. `always_ff`

`always_ff` は禁止です。ただし rtl primitive では例外とします。

## 2. `always_comb`

`always_comb` は極力禁止です。組み合わせ回路は `assign` 文で記述してください。

## 3. `always_latch`

`always_latch` は禁止です。

## 4. 三項演算子のチェーン

三項演算子のチェーンは極力避けてください。各条件が排他的な場合は、OR でつないでください。

良い例:

```systemverilog
assign out = (a_valid ? a_out : 0)  |
                  (b_valid ? b_out :0);
```

悪い例:

```systemverilog
assign out = a_valid ? a_out : b_valid ? b_out : 0);
```

## 5. 命名

- 信号名とモジュール名は `snake_case` とします。
- 定数名は ALL CAPS とします。

## 6. ファイル構成

1 ファイルに 1 モジュールとします。モジュール名はファイル名と一致させてください。
