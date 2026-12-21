{
  $require($subjectId == {{interactionId}}),
  $require($subjectPolicy == {{policyId}}),
  $require($subjectVault == {{vault}}),
  $require($subjectNativeValue == 0),
  $require($subjectArgCount == 3),

  let usdIn = $valueUsd(@token(circle/usdc), $subjectArg(0), 90000),
  let ethPrice = $price(@token(weth/weth), 18, 90000),
  let minimumEth = $floor(usdIn * 1000000000000000000 * {{keepBps}} / ethPrice / 10000),
  $require($subjectArg(1) >= minimumEth),

  $require($write({{registry}}, 0x4671fe19, {
    $subjectPolicy, {{meterId}}, 86400, $subjectArg(0), {{dailyUsdc}}, $subjectVault, 0, 0, 0
  }))
}
