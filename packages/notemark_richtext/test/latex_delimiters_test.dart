import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

String _plainText(TextBlockNode block) => block.inlines
    .map((InlineNode node) => node.formula ? '\\(${node.text}\\)' : node.text)
    .join();

void main() {
  const MarkdownCodec codec = MarkdownCodec();

  test(r'\[ ... \] 与单行 $$ ... $$ 都解码为公式块，内容保留反斜杠与下划线', () {
    final RichTextDocument doc = codec.decode(
      '上文\n\n'
      '\\[\n'
      r'\hat A_i=\frac{R_i-\mu}{\sigma+\delta}'
      '\n\\]\n\n'
      r'$$ E = mc^2 $$' '\n\n下文',
    );
    final List<CodeBlockNode> formulas = doc.blocks.items
        .whereType<CodeBlockNode>()
        .where((b) => b.type == BlockType.formula)
        .toList();
    expect(formulas, hasLength(2));
    expect(formulas[0].code, r'\hat A_i=\frac{R_i-\mu}{\sigma+\delta}');
    expect(formulas[1].code, 'E = mc^2');
    // 前后普通段落不被公式块吞掉。
    final List<TextBlockNode> texts = doc.blocks.items
        .whereType<TextBlockNode>()
        .toList();
    expect(texts.map(_plainText), ['上文', '下文']);
  });

  test(r'未闭合的 \[ 不会把后文整段吞成公式块', () {
    final RichTextDocument doc = codec.decode('开头\n\\[\n没有收尾\n\n后文段落');
    expect(
      doc.blocks.items.whereType<CodeBlockNode>().where(
        (b) => b.type == BlockType.formula,
      ),
      isEmpty,
    );
    final String plain = doc.blocks.items
        .whereType<TextBlockNode>()
        .map(_plainText)
        .join('\n');
    expect(plain, contains('后文段落'));
  });

  test(r'\( ... \) 解码为行内公式，反斜杠与下划线保持原样且不被斜体吃掉', () {
    final RichTextDocument doc = codec.decode(
      r'采样概率比是 \(1-\varepsilon\)，优势写作 \(A_i\)，**粗体** 仍生效。',
    );
    final TextBlockNode block = doc.blocks.items.single as TextBlockNode;
    final List<InlineNode> formulas = block.inlines
        .where((InlineNode node) => node.formula)
        .toList();
    expect(formulas.map((node) => node.text), [
      r'1-\varepsilon',
      r'A_i',
    ]);
    expect(
      block.inlines.where((node) => node.text.contains('粗体')).single.marks,
      contains(InlineMark.bold),
    );
    expect(_plainText(block), contains(r'\(1-\varepsilon\)'));
  });

  test('公式块与行内公式编码后再解码语义不变', () {
    final RichTextDocument doc = codec.decode(
      '公式\n\n\\[\n'
      'x_i^2\n'
      '\\]\n\n正文 \\(a_j+b\\) 结束。',
    );
    final String encoded = codec.encode(doc);
    final RichTextDocument again = codec.decode(encoded);
    final CodeBlockNode formula = again.blocks.items
        .whereType<CodeBlockNode>()
        .singleWhere((b) => b.type == BlockType.formula);
    expect(formula.code, 'x_i^2');
    final TextBlockNode text = again.blocks.items
        .whereType<TextBlockNode>()
        .singleWhere((b) => _plainText(b).contains('正文'));
    expect(
      text.inlines.where((n) => n.formula).map((n) => n.text),
      contains('a_j+b'),
    );
  });
}
