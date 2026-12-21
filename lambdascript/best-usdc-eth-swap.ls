{
  $require($subjectPolicy == {{policyId}}),
  $require($subjectVault == {{vault}}),
  $require($subjectNativeValue == 0),
  $require($subjectArgCount == 3),
  $require($arg0 > 0 && $arg1 > 0),
  $require($time <= $arg2),

  let route = {
    let uniswap = 4 * @contract(uniswap/view-quoter).quoteExactInputSingleWithPool({
      @token(circle/usdc), @token(weth/weth), $arg0, @contract(uniswap/usdc-weth-500), 500, 0
    }) + 2,
    let sushi = 4 * @contract(uniswap/view-quoter).quoteExactInputSingleWithPool({
      @token(circle/usdc), @token(weth/weth), $arg0, @contract(sushi/usdc-weth-500), 500, 0
    }) + 1,
    let bestV3 = if(uniswap > sushi, uniswap, sushi),
    let woofi = {
      let price = $readWords(@contract(woofi/oracle), 0xaea91078, {$address(@token(weth/weth))}, [0, 1]),
      if(price[1] == 1 && @contract(woofi/pool).paused() == 0,
        4 * @contract(woofi/pool).query(@token(circle/usdc), @token(weth/weth), $arg0), 0)
    },
    if(bestV3 > woofi, bestV3, woofi)
  },
  let venue = route % 4,
  let quoted = $idiv(route, 4),
  $require(quoted >= $arg1),

  let wethBefore = @token(weth/weth).balanceOf($this),

  if(venue == 2, {
    $require(@token(circle/usdc).approve(@contract(uniswap/swap-router), $arg0)),
    @contract(uniswap/swap-router).exactInputSingle{value: 0}({
      @token(circle/usdc), @token(weth/weth), 500, $this, $arg2, $arg0, $arg1, 0
    }),
    $require(@token(circle/usdc).allowance($this, @contract(uniswap/swap-router)) == 0)
  }, if(venue == 1, {
    $require(@token(circle/usdc).approve(@contract(sushi/swap-router), $arg0)),
    @contract(sushi/swap-router).exactInputSingle{value: 0}({
      @token(circle/usdc), @token(weth/weth), 500, $this, $arg2, $arg0, $arg1, 0
    }),
    $require(@token(circle/usdc).allowance($this, @contract(sushi/swap-router)) == 0)
  }, {
    $require(@token(circle/usdc).transfer(@contract(woofi/pool), $arg0)),
    @contract(woofi/pool).swap(@token(circle/usdc), @token(weth/weth), $arg0, $arg1, $this, $this)
  })),

  let received = @token(weth/weth).balanceOf($this) - wethBefore,
  $require(received >= quoted),
  @token(weth/weth).withdraw(received)
}
