'use strict'

const dns = require('dns')
const http = require('http')
const https = require('https')
const net = require('net')
const ipaddr = require('ipaddr.js')

const fetch = require('node-fetch')

const LOCAL_NETWORK_ERROR =
  'Local network requests are not allowed. To allow, use ALLOW_LOCAL_NETWORK=true environment variable'

// Only globally routable unicast addresses are allowed: this rejects private, loopback,
// link-local, CGNAT, multicast and reserved ranges, and IPv6 forms that embed an IPv4
// address (mapped, 6to4, Teredo, NAT64) unless the embedded address is itself public
function isPublicAddress(address) {
  if (!ipaddr.isValid(address)) return false
  let addr = ipaddr.parse(address)
  if (addr.kind() === 'ipv6' && addr.isIPv4MappedAddress()) addr = addr.toIPv4Address()
  return addr.range() === 'unicast'
}

// Resolves every address of the hostname and refuses the connection if any is non-public.
// Used as the agents' lookup, so the check applies to the address actually connected to,
// including after redirects and if DNS answers change between requests
function publicOnlyLookup(hostname, options, callback) {
  dns.lookup(hostname, { ...options, all: true }, (err, addresses) => {
    if (err) return callback(err)
    if (!addresses.length || addresses.some((a) => !isPublicAddress(a.address))) {
      return callback(new Error(LOCAL_NETWORK_ERROR))
    }
    if (options.all) return callback(null, addresses)
    callback(null, addresses[0].address, addresses[0].family)
  })
}

const publicHttpAgent = new http.Agent({ lookup: publicOnlyLookup })
const publicHttpsAgent = new https.Agent({ lookup: publicOnlyLookup })

// node-fetch calls this for the initial request and every redirect. Node skips the agent's
// lookup for IP literals, so those are checked here
function publicOnlyAgent(parsedUrl) {
  const host = parsedUrl.hostname.replace(/^\[|\]$/g, '')
  if (net.isIP(host) && !isPublicAddress(host)) throw new Error(LOCAL_NETWORK_ERROR)
  return parsedUrl.protocol === 'http:' ? publicHttpAgent : publicHttpsAgent
}

async function isLocalNetworkUrl(url) {
  const hostname = new URL(url).hostname.replace(/^\[|\]$/g, '')
  if (net.isIP(hostname)) return !isPublicAddress(hostname)
  const addresses = await dns.promises.lookup(hostname, { all: true })
  return !addresses.length || addresses.some((a) => !isPublicAddress(a.address))
}

async function makeNetworkRequest({ url, data, headersData, logger }) {
  const allowLocalNetwork = process.env.ALLOW_LOCAL_NETWORK === 'true'
  // Early check for a clear error; publicOnlyAgent enforces it on every connection
  if (!allowLocalNetwork && (await isLocalNetworkUrl(url))) {
    return {
      success: false,
      error: LOCAL_NETWORK_ERROR,
      duration: 0,
      responseCode: null,
      responseBody: null
    }
  }

  const httpSuccessCodes = [200, 201, 202, 204]
  const headers = { 'Content-Type': 'application/json' }
  for (const k in headersData) headers[k] = headersData[k]

  logger.info('attempting POST request.')
  const t0 = Date.now()

  try {
    const response = await fetch(url, {
      method: 'POST',
      body: JSON.stringify(data),
      headers,
      agent: allowLocalNetwork ? undefined : publicOnlyAgent,
      follow: 2, // follow max 2 redirects (fetch defaults to 20)
      timeout: 10 * 1000, // timeout after 10sec (defaults to no timeout)
      size: 500 * 1000 // 500kb max response size, to accommodate various error responses (defaults to no limit)
    }).then(async (res) => ({ status: res.status, body: await res.text() }))

    logger.debug({ response }, 'Server responded.')
    const error =
      httpSuccessCodes.indexOf(response.status) === -1
        ? `HTTP response code: ${response.status}`
        : ''
    const success = httpSuccessCodes.indexOf(response.status) !== -1
    return {
      success,
      error,
      duration: (Date.now() - t0) / 1000,
      responseCode: response.status,
      responseBody: response.body
    }
  } catch (e) {
    return {
      success: false,
      error: e.toString(),
      duration: (Date.now() - t0) / 1000,
      responseCode: null,
      responseBody: null
    }
  }
}

module.exports = { makeNetworkRequest, isLocalNetworkUrl, isPublicAddress }
