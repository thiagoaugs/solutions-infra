<#
.SYNOPSIS
  Atalho para acordar/hibernar um produto num ambiente no GCP (Windows / PowerShell).

.EXAMPLE
  .\gcp\despertador.ps1 swell homologacao acordar      # liga a homologação do Swell para testar (2h, depois hiberna sozinha)
  .\gcp\despertador.ps1 roots homologacao acordar 4    # liga a homologação da Roots por 4 horas
  .\gcp\despertador.ps1 swell homologacao hibernar     # desliga agora
  .\gcp\despertador.ps1 roots producao acordar         # produção fora do horário (pede confirmação)
  .\gcp\despertador.ps1 swell producao status          # mostra o estado

  Requer o gcloud instalado e logado (gcloud auth login) com permissão para executar o job no projeto.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('swell', 'roots')]
    [string]$Produto,
    [Parameter(Mandatory = $true, Position = 1)]
    [ValidateSet('homologacao', 'producao')]
    [string]$Ambiente,
    [Parameter(Position = 2)]
    [ValidateSet('acordar', 'hibernar', 'status', 'verificar')]
    [string]$Acao = 'status',
    [Parameter(Position = 3)]
    [int]$Horas = 0
)

$arquivo = Join-Path $PSScriptRoot "ambientes\$Produto-$Ambiente.env"
$config = @{}
Get-Content $arquivo | ForEach-Object {
    if ($_ -match '^\s*([A-Z_]+)="?([^"#]*)"?') { $config[$Matches[1]] = $Matches[2].Trim() }
}
if ($config['PROJETO'] -like 'troque-pelo-id-do-projeto*') {
    Write-Error "Ajuste PROJETO em gcp\ambientes\$Produto-$Ambiente.env"
    exit 1
}
if ($Ambiente -eq 'producao' -and $Acao -in @('acordar', 'hibernar')) {
    $confirmacao = Read-Host "ATENÇÃO: PRODUÇÃO do $Produto ($($config['PROJETO'])). Digite o ID do projeto para confirmar"
    if ($confirmacao -ne $config['PROJETO']) { Write-Host 'Cancelado.'; exit 1 }
}
if ($Horas -le 0) { $Horas = [int]$config['HORAS_EXTRAS_PADRAO'] }

$job = "$Produto-despertador"
$argumentos = if ($Acao -eq 'acordar') { "acordar,$Horas" } else { $Acao }
Write-Host "[$Produto $Ambiente] executando despertador: $argumentos (pode levar alguns minutos ao ligar o banco)..."
gcloud run jobs execute $job --project $config['PROJETO'] --region $config['REGIAO'] --args=$argumentos --wait
if ($LASTEXITCODE -eq 0) {
    Write-Host "Pronto. Log da execução: Console > Cloud Run > Jobs > $job > Execuções"
}
