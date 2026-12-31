import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  const codec = MarkdownCodec();

  test('全角竖线与省略表头竖线的单列表格仍按表格解析', () {
    final fullWidth = codec.decode('｜列甲｜列乙｜\n｜---｜---｜\n｜一｜二｜');
    final table = fullWidth.blocks.items.single;
    expect(table, isA<TableBlockNode>());
    final fullTable = (table as TableBlockNode).table;
    expect(fullTable.cellAt(0, 0).text, '列甲');
    expect(fullTable.cellAt(1, 1).text, '二');

    final single = codec.decode('仅一列\n| --- |\n| 单元格 |');
    expect(single.blocks.items.single, isA<TableBlockNode>());
    expect((single.blocks.items.single as TableBlockNode).table.rowCount, 2);

    // 普通 setext 标题不能被误判为表格。
    final heading = codec.decode('标题\n---');
    expect(heading.blocks.items.single, isA<TextBlockNode>());
    expect(
      (heading.blocks.items.single as TextBlockNode).type,
      BlockType.heading2,
    );
  });

  test('单元格内的公式、行内代码中的竖线不切列，<br> 转为格内换行', () {
    final document = codec.decode(
      r'| 公式 | 代码 | 说明 |'
      '\n|---|---|---|\n'
      r'| $a|b$ | `x|y` | 第一行<br>第二行 |',
    );
    final table = (document.blocks.items.single as TableBlockNode).table;
    expect(table.columnCount, 3);
    expect(table.cellAt(1, 0).text, 'a|b');
    expect(table.cellAt(1, 0).inlines.single.formula, isTrue);
    expect(table.cellAt(1, 0).inlines.single.text, 'a|b');
    expect(table.cellAt(1, 1).text, 'x|y');
    expect(table.cellAt(1, 2).text, '第一行\n第二行');

    final restored =
        codec.decode(codec.encode(document)).blocks.items.single
            as TableBlockNode;
    expect(restored.table.cellAt(1, 0).text, 'a|b');
    expect(restored.table.cellAt(1, 0).inlines.single.formula, isTrue);
  });
}
