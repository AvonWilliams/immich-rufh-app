import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

typedef UncleanedDownloadName = ({int line, String source});

const _taskTypes = {'DownloadTask', 'ParallelDownloadTask', 'UriDownloadTask', 'DataTask'};

List<UncleanedDownloadName> findUncleanedDownloadNames(String source) {
  final parsed = parseString(content: source);
  final visitor = _DownloadTaskVisitor();
  parsed.unit.accept(visitor);

  final lines = source.split('\n');
  return [
    for (final offset in visitor.offsets)
      if (parsed.lineInfo.getLocation(offset).lineNumber case final line) (line: line, source: lines[line - 1].trim()),
  ];
}

class _DownloadTaskVisitor extends RecursiveAstVisitor<void> {
  final offsets = <int>[];

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _check(node, node.constructorName.type.name.lexeme, node.argumentList);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _check(node, node.methodName.name, node.argumentList);
    if (node.target case SimpleIdentifier(:final name)) {
      _check(node, name, node.argumentList);
    }
    super.visitMethodInvocation(node);
  }

  void _check(AstNode node, String type, ArgumentList arguments) {
    if (!_taskTypes.contains(type)) {
      return;
    }
    final filename = arguments.arguments
        .whereType<NamedExpression>()
        .where((argument) => argument.name.label.name == 'filename')
        .firstOrNull
        ?.expression;
    if (!_isClean(filename)) {
      offsets.add((filename ?? node).offset);
    }
  }

  bool _isClean(Expression? filename) => switch (filename) {
    SimpleStringLiteral() => true,
    MethodInvocation(target: null, methodName: SimpleIdentifier(name: 'toDownloadFilename')) => true,
    _ => false,
  };
}
