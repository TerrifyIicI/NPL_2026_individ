-- $&* ghc -O2 dpll.hs -o dpll
-- $&* ./dpll sat.cnf 100
-- $&* ./dpll unsat.cnf 100
-- $&* ./dpll sat.cnf 1

import System.Environment (getArgs)
import System.Exit (exitFailure)
import Data.List (nub, (\\))
import Data.Maybe (listToMaybe)
import Text.Read (readMaybe)
import Control.Monad (guard)

-- Types
type Var = Int
type Literal = Int  -- positive = variable, negative = negation
type Clause = [Literal]
type Formula = [Clause]
type Model = [(Var, Bool)]

data Result = SAT Model | UNSAT | ResourceLimit deriving (Eq)

instance Show Result where
  show (SAT model) = "SAT\nModel: " ++ showModel model
  show UNSAT = "UNSAT"
  show ResourceLimit = "RESOURCE_LIMIT"

showModel :: Model -> String
showModel = unwords . map (\(v, val) -> show v ++ "=" ++ if val then "T" else "F")

-- Parse DIMACS CNF format
parseDIMACS :: String -> Maybe (Int, Formula)
parseDIMACS content =
  case filter (\ws -> not (null ws) && head ws /= "c") (map words (lines content)) of
    (["p", "cnf", nVars, nClauses] : clauseLines) -> do
      countVars <- readMaybe nVars
      countClauses <- readMaybe nClauses
      guard (countVars >= 0 && countClauses >= 0)
      literals <- traverse readMaybe (concat clauseLines)
      clauses <- splitClauses literals
      guard (length clauses == countClauses)
      guard (all (all (\lit -> lit /= minBound && abs lit <= countVars)) clauses)
      return (countVars, clauses)
    _ -> Nothing
  where
    splitClauses [] = Just []
    splitClauses xs =
      case break (== 0) xs of
        (clause, 0:rest) -> (clause :) <$> splitClauses rest
        _ -> Nothing

-- Main DPLL algorithm; limit bounds recursive branching depth.
dpll :: Formula -> Model -> Int -> Result
dpll formula model limit
  | limit <= 0 = ResourceLimit
  | hasEmptyClause formula = UNSAT
  | null formula = SAT model  -- Empty formula is satisfiable
  | otherwise =
      let (formula', model') = unitPropagate formula model
      in case () of
           _ | hasEmptyClause formula' -> UNSAT
             | null formula' -> SAT model'
             | otherwise ->
                 case chooseVariable formula' model' of
                   Nothing -> SAT model'  -- All variables assigned
                   Just var ->
                     -- Try assigning True first
                     case dpll (assignLiteral var formula') ((var, True):model') (limit - 1) of
                       UNSAT -> dpll (assignLiteral (-var) formula') ((var, False):model') (limit - 1)
                       result -> result

-- Check if formula contains an empty clause
hasEmptyClause :: Formula -> Bool
hasEmptyClause = any null

-- Unit propagation: repeatedly apply unit clauses
unitPropagate :: Formula -> Model -> (Formula, Model)
unitPropagate formula model =
  case findUnitClause formula of
    Nothing -> (formula, model)
    Just lit ->
      let formula' = assignLiteral lit formula
          var = abs lit
          val = lit > 0
          model' = (var, val) : model
      in unitPropagate formula' model'

-- Find a unit clause (clause with single literal)
findUnitClause :: Formula -> Maybe Literal
findUnitClause formula =
  listToMaybe [lit | [lit] <- formula]

-- Assign a literal (simplify formula)
assignLiteral :: Literal -> Formula -> Formula
assignLiteral lit formula =
  let satisfied = filter (lit `elem`) formula
      remaining = formula \\ satisfied
      simplified = map (filter (/= (-lit))) remaining
  in simplified

-- Choose next variable to branch on
chooseVariable :: Formula -> Model -> Maybe Var
chooseVariable formula model =
  let assigned = map fst model
      vars = nub [abs lit | clause <- formula, lit <- clause]
      unassigned = vars \\ assigned
  in listToMaybe unassigned

-- Verify that model satisfies the formula
verifyModel :: Formula -> Model -> Bool
verifyModel formula model = all (clauseSatisfied model) formula

clauseSatisfied :: Model -> Clause -> Bool
clauseSatisfied model clause = any (literalTrue model) clause

literalTrue :: Model -> Literal -> Bool
literalTrue model lit =
  let var = abs lit
      expected = lit > 0
  in case lookup var model of
       Just val -> val == expected
       Nothing -> False  -- Unassigned variable

-- Main
main :: IO ()
main = do
  args <- getArgs
  if length args /= 2
    then do
      putStrLn "Usage: dpll <input.cnf> <limit>"
      exitFailure
    else do
      let [filename, limitStr] = args
      content <- readFile filename
      case parseDIMACS content of
        Nothing -> do
          putStrLn "Error: Invalid DIMACS format"
          exitFailure
        Just (_, formula) -> do
          case readMaybe limitStr of
            Nothing -> putStrLn "Error: Invalid search limit" >> exitFailure
            Just limit -> case dpll formula [] limit of
                SAT model -> do
                  putStrLn "SAT"
                  putStrLn $ "Model: " ++ showModel model
                  if verifyModel formula model
                    then putStrLn "Verified: OK"
                    else putStrLn "Verified: FAILED"
                UNSAT -> putStrLn "UNSAT"
                ResourceLimit -> do
                  putStrLn "RESOURCE_LIMIT"
                  putStrLn $ "Branch depth limit reached: " ++ show limit
