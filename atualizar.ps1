$ErrorActionPreference = "Continue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$base = "https://site.api.espn.com/apis/site/v2/sports/football/nfl"
$web  = "https://site.web.api.espn.com/apis/common/v3/sports/football/nfl"
$pasta = Split-Path -Parent $MyInvocation.MyCommand.Path

function Get-Json($url) {
  for ($i = 1; $i -le 3; $i++) {
    try {
      $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30
      $txt = [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray())
      return ($txt | ConvertFrom-Json)
    } catch { Start-Sleep -Milliseconds 800 }
  }
  return $null
}
function Num($x) { $o = 0.0; if ([double]::TryParse(([string]$x -replace ",", ""), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$o)) { return [int]$o } else { return 0 } }
function ToLocal($v) {
  if ($v -is [datetime]) { $o = [DateTimeOffset]::new($v.ToUniversalTime(), [TimeSpan]::Zero) }
  else { $o = [DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal) }
  return $o.ToOffset([TimeSpan]::FromHours(-3))
}
$CHAVES = "PASS","PTD","ATT","RUSH","CAR","REC","RECP","TGT","TD","VOL"
function Ler-Jogos($g) {
  $idx = @{}
  for ($i = 0; $i -lt $g.names.Count; $i++) { $idx[$g.names[$i]] = $i }
  $lista = @()
  foreach ($st in @($g.seasonTypes | Where-Object { $_.displayName -match "Regular Season|Postseason" })) {
    foreach ($cat in $st.categories) {
      foreach ($e in $cat.events) {
        $prop = $g.events.PSObject.Properties[[string]$e.eventId]
        if (-not $prop) { continue }
        $info = $prop.Value
        $s = $e.stats
        $v = { param($n) if ($idx.ContainsKey($n)) { Num $s[$idx[$n]] } else { 0 } }
        $dt = ToLocal $info.gameDate
        $car = & $v "rushingAttempts"; $tgt = & $v "receivingTargets"
        $lista += [pscustomobject]@{ ts = $dt.ToUnixTimeSeconds(); d = $dt.ToString("d/M"); opp = $info.opponent.abbreviation; home = ($info.atVs -eq "vs"); res = $info.gameResult
          PASS = (& $v "passingYards"); PTD = (& $v "passingTouchdowns"); ATT = (& $v "passingAttempts"); RUSH = (& $v "rushingYards"); CAR = $car
          REC = (& $v "receivingYards"); RECP = (& $v "receptions"); TGT = $tgt; TD = ((& $v "rushingTouchdowns") + (& $v "receivingTouchdowns")); VOL = ($car + $tgt) }
      }
    }
  }
  $lista = @($lista | Sort-Object ts)
  # resumo da temporada inteira (media e desvio padrao)
  $script:temp = [ordered]@{ n = $lista.Count }
  foreach ($k in $CHAVES) {
    $v = @(foreach ($j in $lista) { $j.$k })
    if ($v.Count -eq 0) { continue }
    $m = ($v | Measure-Object -Average).Average
    $q = 0.0; foreach ($x in $v) { $q += ($x - $m) * ($x - $m) }
    $dp = if ($v.Count -gt 1) { [Math]::Sqrt($q / ($v.Count - 1)) } else { 0 }
    $script:temp[$k] = @([Math]::Round($m, 3), [Math]::Round($dp, 3))
  }
  return @($lista | Select-Object -Last 10)
}
# quanto cada defesa cede por jogo em relacao a media da liga (1.05 = cede 5% a mais)
function Ler-Defesa($ano) {
  $def = @{}
  try {
    $bt = Get-Json "$web/statistics/byteam?season=$ano&seasontype=2&limit=50"
    $nomes = @{}
    foreach ($cat in $bt.categories) { if ($cat.names -and -not $nomes.ContainsKey($cat.name)) { $nomes[$cat.name] = @($cat.names) } }
    $cede = @{}
    foreach ($t in $bt.teams) {
      $adv = @{}; $gp = 0
      foreach ($cat in $t.categories) {
        $n = $nomes[$cat.name]
        if (-not $n) { continue }
        if ([string]$cat.displayName -like "Opponent*") {
          for ($i = 0; $i -lt $n.Count; $i++) { $k = $cat.name + "." + $n[$i]; if (-not $adv.ContainsKey($k)) { $adv[$k] = $cat.values[$i] } }
        } elseif ($cat.name -eq "general") {
          $i = [Array]::IndexOf($n, "gamesPlayed"); if ($i -ge 0) { $gp = $cat.values[$i] }
        }
      }
      if ($gp -le 0) { continue }
      $cede[$t.team.abbreviation] = @{ gp = $gp
        PASS = $adv["passing.passingYards"] / $gp; REC = $adv["passing.passingYards"] / $gp
        RUSH = $adv["rushing.rushingYards"] / $gp; RECP = $adv["receiving.receptions"] / $gp
        PTD = $adv["passing.passingTouchdowns"] / $gp
        TD = ($adv["rushing.rushingTouchdowns"] + $adv["receiving.receivingTouchdowns"]) / $gp }
    }
    if ($cede.Count -lt 32) { throw "so $($cede.Count) times" }
    foreach ($k in "PASS","RUSH","REC","RECP","TD","PTD") {
      $liga = ($cede.Values | ForEach-Object { [double]$_[$k] } | Measure-Object -Average).Average
      if (-not $liga) { continue }
      foreach ($time in $cede.Keys) {
        # com menos de 4 jogos o numero ainda nao diz nada
        if ($cede[$time].gp -lt 4 -or -not $cede[$time][$k]) { continue }
        if (-not $def.ContainsKey($time)) { $def[$time] = @{} }
        $def[$time][$k] = [Math]::Round($cede[$time][$k] / $liga, 4)
      }
    }
  } catch { Write-Host "Aviso: nao li as defesas ($($_.Exception.Message))."; return @{} }
  return $def
}

$url = "$base/scoreboard"
if ($args.Count -gt 0) { $url += "?" + $args[0] }
$sb = Get-Json $url
if (-not $sb -or -not $sb.events) { Write-Host "ERRO: nao consegui ler os jogos da semana."; exit 1 }

$dias = "dom","seg","ter","qua","qui","sex",("s" + [char]0xE1 + "b")
$jogos = @(); $players = @(); $n = 0
foreach ($ev in ($sb.events | Sort-Object { ToLocal $_.date })) {
  if ($ev.status.type.state -eq "post") { continue }   # jogo encerrado sai da lista
  $comp = $ev.competitions[0]
  $tcasa = $comp.competitors | Where-Object { $_.homeAway -eq "home" } | Select-Object -First 1
  $tfora = $comp.competitors | Where-Object { $_.homeAway -eq "away" } | Select-Object -First 1
  $quando = ToLocal $ev.date
  $hora = $dias[[int]$quando.DayOfWeek] + " " + $quando.ToString("dd/MM HH:mm")
  $label = $tfora.team.abbreviation + " @ " + $tcasa.team.abbreviation
  $jogos += [pscustomobject]@{ label = $label; hora = $hora }
  foreach ($t in @(@{ c = $tcasa; o = $tfora; casa = $true }, @{ c = $tfora; o = $tcasa; casa = $false })) {
    $rost = Get-Json ("$base/teams/" + $t.c.team.id + "/roster")
    if (-not $rost) { Write-Host ("Falhou elenco " + $t.c.team.abbreviation); continue }
    $atl = @($rost.athletes | Where-Object { $_.position -eq "offense" } | ForEach-Object { $_.items } | Where-Object { "QB","RB","WR","TE","FB" -contains $_.position.abbreviation })
    foreach ($a in $atl) {
      $n++
      Write-Host ("[{0}] {1} ({2})" -f $n, $a.displayName, $t.c.team.abbreviation)
      $g = Get-Json ("$web/athletes/" + $a.id + "/gamelog")
      Start-Sleep -Milliseconds 100
      if (-not $g -or -not $g.names) { continue }
      $jg = @(Ler-Jogos $g)
      if ($jg.Count -lt 3) { continue }
      $pos = $a.position.abbreviation
      $uso = if ($pos -eq "QB") { "ATT" } else { "VOL" }
      $minimo = if ($pos -eq "QB") { 10 } else { 3 }
      if (($jg | Measure-Object -Property $uso -Average).Average -lt $minimo) { continue }
      $inj = ""
      if ($a.injuries -and @($a.injuries).Count -gt 0) { try { $inj = [string]$a.injuries[0].status } catch {} }
      $players += [pscustomobject]@{ nome = $a.displayName; time = $t.c.team.abbreviation; pos = $pos; adv = $t.o.team.abbreviation; casa = $t.casa; jogoLabel = $label; hora = $hora; lesao = $inj; jogos = $jg; temp = $script:temp }
    }
  }
}
$agora = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(-3)).ToString("dd/MM/yyyy HH:mm")
$saida = [pscustomobject]@{ atualizado = $agora; semana = $sb.week.number; jogos = $jogos; jogadores = $players; defesa = (Ler-Defesa $sb.season.year) }
Write-Host ""
Write-Host ("PRONTO: {0} jogos, {1} jogadores." -f @($jogos).Count, @($players).Count)
# sem jogadores (fim de semana encerrado ou entre temporadas): mantem o arquivo anterior
if (@($players).Count -eq 0) { exit 1 }
$json = $saida | ConvertTo-Json -Depth 6 -Compress
[IO.File]::WriteAllText((Join-Path $pasta "data.js"), "window.BAKUN = $json;", (New-Object Text.UTF8Encoding($false)))
