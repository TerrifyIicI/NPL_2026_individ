% $&* swipl -q -s regex.pl -g regex:main -t halt -- 'a(b|c)*' fullmatch abcb
% $&* swipl -q -s regex.pl -g regex:main -t halt -- 'ab' search zzabxab
% $&* swipl -q -s regex.pl -g regex:main -t halt -- 'a(b|c)*' fullmatch abdx

:- module(regex, [main/0]).

% Main entry point
main :-
    current_prolog_flag(argv, [Pattern, Mode, Text]),
    atom_chars(Pattern, PatternChars),
    atom_chars(Text, TextChars),
    parse_pattern(PatternChars, AST),
    (Mode = 'fullmatch' ->
        (fullmatch(AST, TextChars) ->
            format('Pattern: ~w~nText: ~w~nResult: true (fullmatch)~n', [Pattern, Text])
        ;
            format('Pattern: ~w~nText: ~w~nResult: false (fullmatch)~n', [Pattern, Text])
        )
    ; Mode = 'search' ->
        findall(Pos, search_at(AST, TextChars, Pos), RawPositions),
        sort(RawPositions, Positions),
        format('Pattern: ~w~nText: ~w~nPositions: ~w~n', [Pattern, Text, Positions])
    ;
        format('Unknown mode: ~w~n', [Mode])
    ).

% Parse pattern into AST
parse_pattern(Chars, AST) :-
    phrase(pattern(AST), Chars).

% DCG for pattern parsing
pattern(AST) --> alternation(AST).

% Alternation: lowest precedence (a|b)
alternation(alt(Left, Right)) -->
    sequence(Left), ['|'], alternation(Right).
alternation(Seq) --> sequence(Seq).

% Sequence: implicit concatenation (ab)
sequence(seq([])) --> [].  % Empty pattern
sequence(seq([H|T])) -->
    repetition(H),
    sequence_rest(T),
    { T \= [] }.
sequence(Single) --> repetition(Single).

sequence_rest([H|T]) -->
    repetition(H),
    sequence_rest(T).
sequence_rest([]) --> [].

% Repetition: *, +, ?
repetition(star(P)) --> atom_expr(P), ['*'].
repetition(plus(P)) --> atom_expr(P), ['+'].
repetition(opt(P)) --> atom_expr(P), ['?'].
repetition(P) --> atom_expr(P).

% Atomic expressions: literals, groups, escaped chars
atom_expr(Group) --> ['('], pattern(Group), [')'].
atom_expr(lit(C)) --> ['\\'], [C].
atom_expr(any) --> ['.'].
atom_expr(lit(C)) --> [C], { \+ member(C, ['*', '+', '?', '.', '|', '(', ')', '\\']) }.

% Matching using DCG with automatic backtracking
fullmatch(AST, Text) :-
    phrase(match(AST), Text).

match(lit(C)) --> [C].
match(any) --> [_].
match(alt(A, B)) --> (match(A) ; match(B)).
match(seq([])) --> [].
match(seq([H|T])) --> match(H), match(seq(T)).
match(star(P)) --> match_star(P).
match(plus(P)) --> match(P), match_star(P).
match(opt(P)) --> match(P).
match(opt(_)) --> [].

% Star matching with infinite loop prevention
% Only continue if we consumed at least one character
match_star(P, S0, S) :-
    match(P, S0, S1),
    S0 \= S1,  % Ensure progress
    match_star(P, S1, S).
match_star(_, S, S).  % Empty match terminates

% Search: find all starting positions where pattern matches
search_at(AST, Text, Position) :-
    append(Prefix, Suffix, Text),
    length(Prefix, Position),
    phrase(match(AST), Suffix, _).
