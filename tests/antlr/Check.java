// Check.java — the bridge to ANTLR for tests/antlr-test.rkt. It decides nothing: for each text
// file <dir>/<n>.sof (n from 0) it runs the lexer and the parser ANTLR generated from
// parser/SqlOnFhir.g4 and prints one line,
//
//   <n> <offset of the first text no lexer rule matches, or -> <the parser's syntax errors>
//       <where its first one is: the offending token's offset, `end` at the end of the text, or -> <tree> | <tokens>
//
// the tree as the rules' names nested as the parse nests them, each token as TYPE:start:stop
// (offsets in characters; a mark by its own text). The Racket test compares.
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import org.antlr.v4.runtime.*;
import org.antlr.v4.runtime.tree.*;

public class Check {
  static int firstLexError;
  static String firstSyntaxError;

  static void tree(ParseTree t, Parser p, StringBuilder out) {
    if (t instanceof ParserRuleContext) {
      out.append('(').append(p.getRuleNames()[((ParserRuleContext) t).getRuleIndex()]);
      for (int i = 0; i < t.getChildCount(); i++) tree(t.getChild(i), p, out);
      out.append(')');
    }
  }

  public static void main(String[] args) throws Exception {
    String dir = args[0];
    int count = Integer.parseInt(args[1]);
    StringBuilder out = new StringBuilder();
    for (int n = 0; n < count; n++) {
      String text = new String(Files.readAllBytes(Paths.get(dir, n + ".sof")), StandardCharsets.UTF_8);
      firstLexError = -1;
      SqlOnFhirLexer lexer = new SqlOnFhirLexer(CharStreams.fromString(text));
      lexer.removeErrorListeners();
      lexer.addErrorListener(new BaseErrorListener() {
        @Override public void syntaxError(Recognizer<?, ?> r, Object symbol, int line, int column, String message, RecognitionException e) {
          if (firstLexError < 0) firstLexError = ((Lexer) r)._tokenStartCharIndex;
        }
      });
      CommonTokenStream tokens = new CommonTokenStream(lexer);
      SqlOnFhirParser parser = new SqlOnFhirParser(tokens);
      parser.removeErrorListeners();
      firstSyntaxError = "-";
      parser.addErrorListener(new BaseErrorListener() {
        @Override public void syntaxError(Recognizer<?, ?> r, Object symbol, int line, int column, String message, RecognitionException e) {
          if (firstSyntaxError.equals("-")) {
            Token k = (Token) symbol;
            firstSyntaxError = k.getType() == Token.EOF ? "end" : Integer.toString(k.getStartIndex());
          }
        }
      });
      ParseTree t = parser.sofFile();
      out.append(n).append(' ').append(firstLexError < 0 ? "-" : Integer.toString(firstLexError)).append(' ')
         .append(parser.getNumberOfSyntaxErrors()).append(' ').append(firstSyntaxError).append(' ');
      tree(t, parser, out);
      out.append(" |");
      Vocabulary names = lexer.getVocabulary();
      for (Token k : tokens.getTokens()) {
        if (k.getType() == Token.EOF) continue;
        String name = names.getSymbolicName(k.getType());
        out.append(' ').append(name != null ? name : k.getText()).append(':').append(k.getStartIndex()).append(':').append(k.getStopIndex());
      }
      out.append('\n');
    }
    System.out.print(out);
  }
}
