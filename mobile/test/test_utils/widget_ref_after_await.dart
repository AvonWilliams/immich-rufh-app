import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

typedef WidgetRefUse = ({int line, String source});

List<WidgetRefUse> findWidgetRefAfterAwait(String source) {
  final parsed = parseString(content: source);
  final visitor = _WidgetRefVisitor();
  parsed.unit.accept(visitor);

  final lines = source.split('\n');
  final offsets = visitor.staleUses.toList()..sort();
  return [
    for (final offset in offsets)
      if (parsed.lineInfo.getLocation(offset).lineNumber case final line) (line: line, source: lines[line - 1].trim()),
  ];
}

enum _Ref {
  unreachable,
  fresh,
  stale;

  _Ref or(_Ref other) => index >= other.index ? this : other;
}

class _WidgetRefVisitor extends RecursiveAstVisitor<void> {
  final staleUses = <int>{};

  Set<String> _names = {};
  _Ref _state = _Ref.fresh;
  _Ref _worst = _Ref.fresh;
  _Ref _atBreak = _Ref.unreachable;
  _Ref _atContinue = _Ref.unreachable;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final outerNames = _names;
    final members = switch (node.body) {
      BlockClassBody(:final members) => members,
      EmptyClassBody() => const <ClassMember>[],
    };
    _names = {
      if (node.extendsClause?.superclass.name.lexeme == 'ConsumerState') 'ref',
      for (final field in members.whereType<FieldDeclaration>())
        if (_isWidgetRef(field.fields.type))
          for (final variable in field.fields.variables) variable.name.lexeme,
    };
    super.visitClassDeclaration(node);
    _names = outerNames;
  }

  @override
  void visitMixinDeclaration(MixinDeclaration node) {
    final outerNames = _names;
    final constraints = node.onClause?.superclassConstraints ?? const <NamedType>[];
    _names = {if (constraints.any((type) => type.name.lexeme == 'ConsumerState')) 'ref'};
    super.visitMixinDeclaration(node);
    _names = outerNames;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) => node.functionExpression.accept(this);

  @override
  void visitFunctionExpression(FunctionExpression node) {
    final parent = node.parent;
    final isBuilder = parent is NamedExpression && parent.name.label.name == 'builder';
    _visitFunction(node.parameters, node.body, isBuilder: isBuilder, runsLater: _runsLater(parent));
  }

  bool _runsLater(AstNode? parent) {
    final arguments = parent is NamedExpression ? parent.parent : parent;
    return switch (arguments?.parent) {
      MethodInvocation(methodName: SimpleIdentifier(name: 'then' || 'whenComplete' || 'catchError')) => true,
      MethodInvocation(target: SimpleIdentifier(name: 'Future')) => true,
      InstanceCreationExpression(constructorName: ConstructorName(:final type)) => type.name.lexeme == 'Future',
      _ => false,
    };
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) => _visitFunction(node.parameters, node.body);

  void _visitFunction(
    FormalParameterList? parameters,
    FunctionBody body, {
    bool isBuilder = false,
    bool runsLater = false,
  }) {
    final (names, state, worst, atBreak, atContinue) = (_names, _state, _worst, _atBreak, _atContinue);
    _names = {..._names};
    for (final parameter in parameters?.parameters ?? const <FormalParameter>[]) {
      final name = parameter.name?.lexeme;
      if (name == null) {
        continue;
      }
      final declared = parameter is DefaultFormalParameter ? parameter.parameter : parameter;
      final type = declared is SimpleFormalParameter ? declared.type : null;
      if (_isWidgetRef(type) || (type == null && isBuilder && name == 'ref')) {
        _names.add(name);
      } else {
        _names.remove(name);
      }
    }
    if (runsLater) {
      _state = _Ref.stale;
    } else if (_state == _Ref.unreachable) {
      _state = _Ref.fresh;
    }
    body.accept(this);
    _names = names;
    _state = state;
    _worst = worst;
    _atBreak = atBreak;
    _atContinue = atContinue;
  }

  bool _isWidgetRef(TypeAnnotation? type) => type is NamedType && type.name.lexeme == 'WidgetRef';

  void _wait() {
    if (_state != _Ref.unreachable) {
      _state = _Ref.stale;
      _worst = _Ref.stale;
    }
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    super.visitAwaitExpression(node);
    _wait();
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (_state == _Ref.stale && _names.contains(node.name) && _isRefUse(node)) {
      staleUses.add(node.offset);
    }
  }

  bool _isRefUse(SimpleIdentifier node) => switch (node.parent) {
    Label() => false,
    PrefixedIdentifier(:final prefix, :final identifier) => prefix == node && identifier.name != 'context',
    PropertyAccess(:final propertyName, :final target) when propertyName == node => target is ThisExpression,
    MethodInvocation(:final methodName) => methodName != node,
    _ => true,
  };

  (_Ref, _Ref) _visitCondition(Expression node) {
    switch (node) {
      case ParenthesizedExpression():
        return _visitCondition(node.expression);
      case PrefixExpression(operator: Token(type: TokenType.BANG)):
        final (whenTrue, whenFalse) = _visitCondition(node.operand);
        return (whenFalse, whenTrue);
      case BinaryExpression(operator: Token(type: TokenType.AMPERSAND_AMPERSAND)):
        final (leftTrue, leftFalse) = _visitCondition(node.leftOperand);
        _state = leftTrue;
        final (rightTrue, rightFalse) = _visitCondition(node.rightOperand);
        return (rightTrue, leftFalse.or(rightFalse));
      case BinaryExpression(operator: Token(type: TokenType.BAR_BAR)):
        final (leftTrue, leftFalse) = _visitCondition(node.leftOperand);
        _state = leftFalse;
        final (rightTrue, rightFalse) = _visitCondition(node.rightOperand);
        return (leftTrue.or(rightTrue), rightFalse);
      case BooleanLiteral(:final value):
        return value ? (_state, _Ref.unreachable) : (_Ref.unreachable, _state);
      case SimpleIdentifier(name: 'mounted') ||
          PrefixedIdentifier(identifier: SimpleIdentifier(name: 'mounted')) ||
          PropertyAccess(propertyName: SimpleIdentifier(name: 'mounted')):
        node.accept(this);
        return (_state == _Ref.stale ? _Ref.fresh : _state, _state);
      default:
        node.accept(this);
        return (_state, _state);
    }
  }

  void _visitBranches(Expression condition, AstNode? pattern, AstNode whenTrue, AstNode? whenFalse) {
    final (stateIfTrue, stateIfFalse) = _visitCondition(condition);
    _state = stateIfTrue;
    pattern?.accept(this);
    whenTrue.accept(this);
    final afterTrue = _state;
    _state = pattern == null ? stateIfFalse : stateIfFalse.or(stateIfTrue);
    whenFalse?.accept(this);
    _state = _state.or(afterTrue);
  }

  @override
  void visitIfStatement(IfStatement node) =>
      _visitBranches(node.expression, node.caseClause, node.thenStatement, node.elseStatement);

  @override
  void visitIfElement(IfElement node) =>
      _visitBranches(node.expression, node.caseClause, node.thenElement, node.elseElement);

  @override
  void visitConditionalExpression(ConditionalExpression node) =>
      _visitBranches(node.condition, null, node.thenExpression, node.elseExpression);

  @override
  void visitBinaryExpression(BinaryExpression node) {
    switch (node.operator.type) {
      case TokenType.AMPERSAND_AMPERSAND || TokenType.BAR_BAR:
        final (whenTrue, whenFalse) = _visitCondition(node);
        _state = whenTrue.or(whenFalse);
      case TokenType.QUESTION_QUESTION:
        node.leftOperand.accept(this);
        final afterLeft = _state;
        node.rightOperand.accept(this);
        _state = _state.or(afterLeft);
      default:
        super.visitBinaryExpression(node);
    }
  }

  void _visitLoop({Expression? condition, required void Function() body, bool waits = false, bool testsFirst = true}) {
    final (outerBreak, outerContinue) = (_atBreak, _atContinue);
    _atBreak = _Ref.unreachable;
    var exit = _Ref.unreachable;
    for (var round = 0; round < 2; round++) {
      final start = _state;
      _atContinue = _Ref.unreachable;
      if (waits) {
        _wait();
      }
      if (testsFirst) {
        final (enter, leave) = condition == null ? (_state, _state) : _visitCondition(condition);
        exit = exit.or(leave);
        _state = enter;
      }
      body();
      _state = _state.or(_atContinue);
      if (!testsFirst) {
        final (again, leave) = _visitCondition(condition!);
        exit = exit.or(leave);
        _state = again;
      }
      _state = _state.or(start);
    }
    _state = exit.or(_atBreak);
    _atBreak = outerBreak;
    _atContinue = outerContinue;
  }

  @override
  void visitWhileStatement(WhileStatement node) =>
      _visitLoop(condition: node.condition, body: () => node.body.accept(this));

  @override
  void visitDoStatement(DoStatement node) =>
      _visitLoop(condition: node.condition, body: () => node.body.accept(this), testsFirst: false);

  @override
  void visitForStatement(ForStatement node) => _visitFor(node.forLoopParts, node.body, node.awaitKeyword);

  @override
  void visitForElement(ForElement node) => _visitFor(node.forLoopParts, node.body, node.awaitKeyword);

  void _visitFor(ForLoopParts parts, AstNode body, Token? awaitKeyword) {
    switch (parts) {
      case ForEachParts(:final iterable):
        iterable.accept(this);
        _visitLoop(body: () => body.accept(this), waits: awaitKeyword != null);
      case ForParts(:final condition, :final updaters):
        switch (parts) {
          case ForPartsWithDeclarations(:final variables):
            variables.accept(this);
          case ForPartsWithExpression(:final initialization):
            initialization?.accept(this);
          case ForPartsWithPattern(:final variables):
            variables.accept(this);
        }
        _visitLoop(
          condition: condition,
          body: () {
            body.accept(this);
            updaters.accept(this);
          },
        );
    }
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    node.expression.accept(this);
    final start = _state;
    final outerBreak = _atBreak;
    _atBreak = _Ref.unreachable;
    var end = start;
    for (final member in node.members) {
      _state = start;
      member.accept(this);
      end = end.or(_state);
    }
    _state = end.or(_atBreak);
    _atBreak = outerBreak;
  }

  @override
  void visitSwitchExpression(SwitchExpression node) {
    node.expression.accept(this);
    final start = _state;
    var end = _Ref.unreachable;
    for (final switchCase in node.cases) {
      _state = start;
      switchCase.accept(this);
      end = end.or(_state);
    }
    _state = end;
  }

  @override
  void visitTryStatement(TryStatement node) {
    final outerWorst = _worst;
    final start = _state;
    _worst = start;
    node.body.accept(this);
    var end = _state;
    final atThrow = _worst;
    for (final clause in node.catchClauses) {
      _state = atThrow;
      clause.accept(this);
      end = end.or(_state);
    }
    if (node.finallyBlock case final block?) {
      _state = _worst;
      block.accept(this);
      _state = end;
      block.accept(this);
    } else {
      _state = end;
    }
    _worst = _worst.or(outerWorst);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    super.visitReturnStatement(node);
    _state = _Ref.unreachable;
  }

  @override
  void visitThrowExpression(ThrowExpression node) {
    super.visitThrowExpression(node);
    _state = _Ref.unreachable;
  }

  @override
  void visitRethrowExpression(RethrowExpression node) => _state = _Ref.unreachable;

  @override
  void visitBreakStatement(BreakStatement node) {
    _atBreak = _atBreak.or(_state);
    _state = _Ref.unreachable;
  }

  @override
  void visitContinueStatement(ContinueStatement node) {
    _atContinue = _atContinue.or(_state);
    _state = _Ref.unreachable;
  }
}
