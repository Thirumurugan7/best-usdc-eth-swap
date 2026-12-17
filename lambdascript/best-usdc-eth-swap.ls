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
    let lfj = {
      let quote = $readWords(@contract(lfj/weth-usdc-10), 0xe77366f8, {$arg0, 0}, [0, 1]),
      if(quote[0] == 0, 4 * quote[1], 0)
    },
    if(bestV3 > lfj, bestV3, lfj)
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
    $require(@token(circle/usdc).transfer(@contract(lfj/weth-usdc-10), $arg0)),
    @contract(lfj/weth-usdc-10).swap(0, $this)
  })),

  let received = @token(weth/weth).balanceOf($this) - wethBefore,
  $require(received >= quoted),
  @token(weth/weth).withdraw(received)
}
