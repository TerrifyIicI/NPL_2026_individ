% $&* erlc sieve.erl
% $&* erl -noshell -s sieve main 200 3 25 normal -s init stop
% $&* erl -noshell -s sieve main 200 3 25 chaos -s init stop

-module(sieve).
-export([main/1]).

%% Entry point
main(Args) ->
    case Args of
        [LimitAtom, WorkersAtom, SegmentAtom] ->
            start(parse_int(LimitAtom), parse_int(WorkersAtom), parse_int(SegmentAtom), normal);
        [LimitAtom, WorkersAtom, SegmentAtom, ModeAtom] ->
            Mode = parse_mode(ModeAtom),
            start(parse_int(LimitAtom), parse_int(WorkersAtom), parse_int(SegmentAtom), Mode);
        _ ->
            io:format("Usage: sieve limit workers segment_size [mode]~n"),
            erlang:halt(1)
    end.

parse_int(Atom) ->
    list_to_integer(atom_to_list(Atom)).

parse_mode(Atom) ->
    case atom_to_list(Atom) of
        "chaos" -> chaos;
        _ -> normal
    end.

%% Main coordinator
start(Limit, NumWorkers, SegmentSize, Mode) ->
    StartTime = erlang:monotonic_time(millisecond),

    % Generate base primes for sieving
    BasePrimes = generate_base_primes(Limit),

    % Create segments
    Segments = create_segments(2, Limit, SegmentSize),

    io:format("Limit: ~p~n", [Limit]),
    io:format("Segments: ~p~n", [length(Segments)]),
    io:format("Workers: ~p~n", [NumWorkers]),
    io:format("BEAM schedulers online: ~p~n", [erlang:system_info(schedulers_online)]),

    % Spawn workers
    Workers = [spawn_monitor(fun worker/0) || _ <- lists:seq(1, NumWorkers)],

    % Start coordinator
    State = #{
        segments => Segments,
        workers => Workers,
        base_primes => BasePrimes,
        results => #{},
        pending => length(Segments),
        retry_count => 0,
        mode => Mode,
        chaos_triggered => false,
        limit => Limit
    },

    % Assign initial work
    State2 = assign_work(State),

    % Main loop
    FinalState = coordinator_loop(State2),

    % Collect and print results
    AllPrimes = collect_primes(FinalState),
    Count = length(AllPrimes),
    MaxPrime = if Count > 0 -> lists:max(AllPrimes); true -> 0 end,

    EndTime = erlang:monotonic_time(millisecond),
    TimeSec = (EndTime - StartTime) / 1000.0,

    io:format("Primes found: ~p~n", [Count]),
    io:format("Max prime: ~p~n", [MaxPrime]),
    io:format("Retry count: ~p~n", [maps:get(retry_count, FinalState)]),
    io:format("Time: ~.2fs~n", [TimeSec]),

    erlang:halt(0).

%% Create segments [lo, hi]
create_segments(Start, Limit, SegmentSize) ->
    create_segments(Start, Limit, SegmentSize, 1, []).

create_segments(Lo, Limit, SegmentSize, SegId, Acc) when Lo =< Limit ->
    Hi = min(Lo + SegmentSize - 1, Limit),
    Segment = {SegId, Lo, Hi, pending, undefined, undefined},
    create_segments(Hi + 1, Limit, SegmentSize, SegId + 1, [Segment | Acc]);
create_segments(_, _, _, _, Acc) ->
    lists:reverse(Acc).

%% Coordinator main loop
coordinator_loop(State) ->
    case maps:get(pending, State) of
        0 -> State;
        _ ->
            receive
                {started, SegId, AttemptId, Pid} ->
                    State2 = handle_started(SegId, AttemptId, Pid, State),
                    coordinator_loop(State2);

                {result, SegId, AttemptId, Primes} ->
                    State2 = handle_result(SegId, AttemptId, Primes, State),
                    State3 = assign_work(State2),
                    coordinator_loop(State3);

                {'DOWN', _Ref, process, Pid, _Reason} ->
                    State2 = handle_down(Pid, State),
                    State3 = assign_work(State2),
                    coordinator_loop(State3)
            end
    end.

%% Handle worker started message
handle_started(SegId, AttemptId, Pid, State) ->
    Segments = maps:get(segments, State),
    Mode = maps:get(mode, State),
    ChaosTriggered = maps:get(chaos_triggered, State),

    % In chaos mode, kill the first worker that starts
    State2 = if
        Mode =:= chaos andalso not ChaosTriggered ->
            io:format("[CHAOS] Killing worker ~p processing segment ~p~n", [Pid, SegId]),
            exit(Pid, kill),
            State#{chaos_triggered => true};
        true ->
            State
    end,

    % Mark segment as running
    Segments2 = lists:map(fun({SId, Lo, Hi, _Status, AId, _}) when SId =:= SegId, AId =:= AttemptId ->
                               {SId, Lo, Hi, running, AId, Pid};
                             (Seg) -> Seg
                          end, Segments),

    case lists:keyfind(SegId, 1, Segments) of
        {SegId, _, _, assigned, AttemptId, Pid} ->
            case Mode =:= chaos andalso not ChaosTriggered of
                true -> ok;
                false -> Pid ! {continue, SegId, AttemptId}
            end;
        _ -> ok
    end,
    State2#{segments => Segments2}.

%% Handle result from worker
handle_result(SegId, AttemptId, Primes, State) ->
    Segments = maps:get(segments, State),
    Results = maps:get(results, State),

    % Check if this is the current attempt for this segment
    case lists:keyfind(SegId, 1, Segments) of
        {SegId, _, _, Status, AttemptId, _} when Status =:= assigned; Status =:= running ->
            % Valid result, mark as completed
            Segments2 = lists:keyreplace(SegId, 1, Segments, {SegId, 0, 0, completed, AttemptId, undefined}),
            Results2 = Results#{SegId => Primes},
            Pending = maps:get(pending, State) - 1,
            State#{segments => Segments2, results => Results2, pending => Pending};
        _ ->
            % Stale result from old attempt, ignore
            State
    end.

%% Handle worker crash
handle_down(Pid, State) ->
    Segments = maps:get(segments, State),
    Workers = maps:get(workers, State),
    RetryCount = maps:get(retry_count, State),

    % Remove the dead worker
    Workers2 = lists:filter(fun({WorkerPid, _}) -> WorkerPid =/= Pid end, Workers),

    % Find segments assigned to this worker and mark as pending
    Segments2 = lists:map(fun({SId, Lo, Hi, Status, _AId, WPid}) when WPid =:= Pid,
                               (Status =:= running orelse Status =:= assigned) ->
                               io:format("[RETRY] Segment ~p reassigned after worker crash~n", [SId]),
                               {SId, Lo, Hi, pending, undefined, undefined};
                             (Seg) -> Seg
                          end, Segments),

    % Spawn a new worker
    NewWorker = spawn_monitor(fun worker/0),

    State#{segments => Segments2, workers => [NewWorker | Workers2], retry_count => RetryCount + 1}.

%% Assign pending segments to idle workers
assign_work(State) ->
    Segments = maps:get(segments, State),
    Workers = maps:get(workers, State),
    BasePrimes = maps:get(base_primes, State),

    % Find pending segments
    PendingSegs = lists:filter(fun({_, _, _, pending, _, _}) -> true; (_) -> false end, Segments),

    % Find idle workers
    BusyWorkers = [WPid || {_, _, _, Status, _, WPid} <- Segments,
                          Status =:= assigned orelse Status =:= running,
                          WPid =/= undefined],
    IdleWorkers = lists:filter(fun({WPid, _}) -> not lists:member(WPid, BusyWorkers) end, Workers),

    % Assign work
    assign_work_loop(PendingSegs, IdleWorkers, Segments, BasePrimes, State).

assign_work_loop([], _, Segments, _, State) ->
    State#{segments => Segments};
assign_work_loop(_, [], Segments, _, State) ->
    State#{segments => Segments};
assign_work_loop([{SegId, Lo, Hi, pending, _, _} | RestSegs], [{WorkerPid, _} | RestWorkers], Segments, BasePrimes, State) ->
    AttemptId = erlang:unique_integer([monotonic, positive]),
    WorkerPid ! {segment, SegId, Lo, Hi, BasePrimes, AttemptId, self()},

    % Update segment status
    Segments2 = lists:keyreplace(SegId, 1, Segments, {SegId, Lo, Hi, assigned, AttemptId, WorkerPid}),

    assign_work_loop(RestSegs, RestWorkers, Segments2, BasePrimes, State).

%% Worker process
worker() ->
    receive
        {segment, SegId, Lo, Hi, BasePrimes, AttemptId, Coordinator} ->
            Coordinator ! {started, SegId, AttemptId, self()},
            receive {continue, SegId, AttemptId} -> ok end,
            Primes = sieve_segment(Lo, Hi, BasePrimes),
            Coordinator ! {result, SegId, AttemptId, Primes},
            worker()
    end.

%% Sieve a single segment
sieve_segment(Lo, Hi, BasePrimes) ->
    % Create bit array for range [Lo, Hi]
    Size = Hi - Lo + 1,
    IsPrime = array:new([{size, Size}, {default, true}]),

    % Mark multiples of base primes
    IsPrime2 = mark_multiples(Lo, Hi, BasePrimes, IsPrime),

    % Collect primes
    collect_segment_primes(Lo, Hi, IsPrime2, []).

mark_multiples(_Lo, _Hi, [], IsPrime) ->
    IsPrime;
mark_multiples(Lo, Hi, [P | Rest], IsPrime) ->
    % Find first multiple of P in [Lo, Hi]
    Start = ((Lo + P - 1) div P) * P,
    Start2 = if Start < P * P -> P * P; true -> Start end,

    IsPrime2 = if
        Start2 > Hi -> IsPrime;
        true -> mark_multiples_loop(Start2, Hi, P, Lo, IsPrime)
    end,
    mark_multiples(Lo, Hi, Rest, IsPrime2).

mark_multiples_loop(N, Hi, P, Lo, IsPrime) when N =< Hi ->
    Idx = N - Lo,
    IsPrime2 = array:set(Idx, false, IsPrime),
    mark_multiples_loop(N + P, Hi, P, Lo, IsPrime2);
mark_multiples_loop(_, _, _, _, IsPrime) ->
    IsPrime.

collect_segment_primes(N, Hi, IsPrime, Acc) when N =< Hi ->
    Idx = N - (Hi - array:size(IsPrime) + 1),
    case array:get(Idx, IsPrime) of
        true -> collect_segment_primes(N + 1, Hi, IsPrime, [N | Acc]);
        false -> collect_segment_primes(N + 1, Hi, IsPrime, Acc)
    end;
collect_segment_primes(_, _, _, Acc) ->
    lists:reverse(Acc).

%% Generate base primes up to sqrt(Limit)
generate_base_primes(Limit) ->
    MaxBase = round(math:sqrt(Limit)),
    simple_sieve(MaxBase).

simple_sieve(N) when N < 2 ->
    [];
simple_sieve(N) ->
    IsPrime = array:new([{size, N + 1}, {default, true}]),
    IsPrime2 = array:set(0, false, array:set(1, false, IsPrime)),
    IsPrime3 = simple_sieve_loop(2, N, IsPrime2),
    collect_primes(2, N, IsPrime3, []).

simple_sieve_loop(P, N, IsPrime) when P * P =< N ->
    IsPrime2 = case array:get(P, IsPrime) of
        true -> mark_simple_multiples(P * P, N, P, IsPrime);
        false -> IsPrime
    end,
    simple_sieve_loop(P + 1, N, IsPrime2);
simple_sieve_loop(_, _, IsPrime) ->
    IsPrime.

mark_simple_multiples(M, N, P, IsPrime) when M =< N ->
    IsPrime2 = array:set(M, false, IsPrime),
    mark_simple_multiples(M + P, N, P, IsPrime2);
mark_simple_multiples(_, _, _, IsPrime) ->
    IsPrime.

collect_primes(P, N, IsPrime, Acc) when P =< N ->
    case array:get(P, IsPrime) of
        true -> collect_primes(P + 1, N, IsPrime, [P | Acc]);
        false -> collect_primes(P + 1, N, IsPrime, Acc)
    end;
collect_primes(_, _, _, Acc) ->
    lists:reverse(Acc).

%% Collect all primes from results
collect_primes(State) ->
    Results = maps:get(results, State),
    AllPrimes = lists:flatten(maps:values(Results)),
    lists:sort(AllPrimes).
