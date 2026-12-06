--[[
            I know u are only using the executeexternal function, but this is a full https module that I made for fun.
            It is open source, so feel free to use it in your projects! :3
    
                                                             
    ▄▄▄                    ▄▄▄▄▄▄                                
   ██▀▀█▄                 █▀██▀▀██              █▄               
   ██ ▄█▀                   ██   ██             ██          ▄    
   ██▀▀█▄ ██ ██             ██   ██ ▄▀▀█▄ ▄██▀█ ████▄ ▄█▀█▄ ████▄
 ▄ ██  ▄█ ██▄██   ▀▀▀▀    ▄ ██   ██ ▄█▀██ ▀███▄ ██ ██ ██▄█▀ ██   
 ▀██████▀▄▄▀██▀           ▀██▀███▀ ▄▀█▄███▄▄██▀▄██ ██▄▀█▄▄▄▄█▀   
            ██                                                   
          ▀▀▀

--]]




-- Main code YAY!


local better_https = {}

function better_https.request(url, method, headers, body)
    local https = require("ssl.https")
    local ltn12 = require("ltn12")

    local response_body = {}
    local res, code, response_headers, status = https.request{
        url = url,
        method = method or "GET",
        headers = headers,
        source = body and ltn12.source.string(body) or nil,
        sink = ltn12.sink.table(response_body)
    }

    return table.concat(response_body), code, response_headers, status
end

function better_https.get(url, headers)
    return better_https.request(url, "GET", headers)
end

function better_https.post(url, headers, body)
    return better_https.request(url, "POST", headers, body)
end

function better_https.loadexternalurl(url)
    local response, code, headers, status = better_https.get(url)
    if code == 200 then
        return response
    else
        error("[Better Https] Failed to load external URL: " .. url)
    end
end

function better_https.executeexternal(url, download)

    if download == true then
        local response, code, headers, status = better_https.get(url)
        if code == 200 then
            loadstring(response)()
        else
            error("[Better Https] Failed to execute external URL: " .. url)
        end

        if download == false then
            local response, code, headers, status = better_https.get(url)
            if code == 200 then
                loadstring(game:HttpGet(url))
                print("[Better Https] External URL executed successfully: ")
            else
                error("[Better Https] Failed to execute external URL: " .. url)
            end
        end
    
  
   
end

print("[Better Https] Maded By Dasher loadaded successfully! :3")

return better_https

--[[
    Yo! This project is open source. 
    If you modify or use this code, credit is appreciated! :3
	Plz dont stole.
]]