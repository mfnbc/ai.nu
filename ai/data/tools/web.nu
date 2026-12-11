use ../../config.nu *
export-env {
    ai-config-env-tools get_weather {
        context: {||
            {
                observation_time: "12:35 PM"
                temparature: 16
                wind_speed: 17
                wind_dir: "W"
                pressure: 1016
                humidity: 87
                cloudcover: 100
                feelslike: 16
                visibility: 16
            }
        }
        schema: {
            description: 'Get the current weather in a given location'
            parameters: {
                type: object
                properties: {
                    location: {
                        type: string
                        description: "The city and state, e.g. San Francisco, CA"
                    },
                    unit: {
                        type: string
                        enum: {|ctx| [celsius fahrenheit] }
                    }
                }
                required: [location]
            }
        }
        handler: {|x, ctx|
            let location = $x.location
            let unit = $x.unit? | default ''
            sleep 2sec
            $ctx | insert unit $unit
        }
    }

    ai-config-env-tools get_current_location {
        context: {

        }
        schema: {
            description: 'Retrieves the current geographical location of the user. It can provide latitude, longitude, and optionally a formatted address.'
            parameters: {
                type: object
                properties: {}
                required: []
            }
        }
        handler: {|x, ctx|
        }
    }

    ai-config-env-tools web_fetch {
        context: {}
        schema: {
            description: "Fetch web content and convert it to Text or Markdown format.",
            parameters: {
              type: object
              properties: {
                url: {
                  type: string
                },
                format: {
                  type: string
                  enum: ["txt", "markdown", "html"],
                  description: "Output format (default: txt)"
                },
                max_chars: {
                  type: number,
                  description: "Cut the page to this many characters (default 12000)"
                }
              },
              required: [url]
            }
        }
        handler: {|x, ctx|
            if ($ctx.proxy? | is-not-empty) {
                {
                    http_proxy: $ctx.proxy
                    https_proxy: $ctx.proxy
                }
                | load-env
            }
            let r = http get -r -e -H {User-Agent: 'ai.nu web_fetch (nushell)'} $x.url
            # text by lynx (the txt branch returned nothing); markdown by html2markdown where it is installed, else text
            let text = {|| $r | ^lynx -dump -stdin -nolist -width=120 -assume_charset=utf-8 -display_charset=utf-8 }
            match $x.format? {
                markdown | md => {
                    let conv = $env.HTML_TO_MARKDOWN? | default 'html2markdown'
                    if (which $conv | is-not-empty) { $r | ^$conv } else { do $text }
                }
                html => { $r }
                _ => { do $text }
            }
            # a page is cut to what a model's context can hold, and says where it came from (for the citation)
            | str substring 0..($x.max_chars? | default 12000)
            | $"Source: ($x.url)\n\n($in)"
        }
    }

    ai-config-env-tools curl {
        context: {
            proxy: ''
        }
        schema: {
            description: "Perform HTTP requests to fetch web content or submit data using curl. It takes a list of parameters that are passed directly to the curl command, excluding the 'curl' keyword itself."
            parameters: {
                type: object,
                properties: {
                    args: {
                        type: array,
                        description: "A list of arguments to pass to the curl command. These can include options like method, URL, headers, data, etc.",
                        items: {
                            type: string,
                            description: "Each argument as a string"
                        }
                    },
                }
                required: [
                    args
                ]
            }
        }
        handler: {|x, ctx|
            let x = if ($x | describe -d).type == 'list' { $x } else { $x.args }
            curl ...$x
        }
    }

    ai-config-env-tools web_search {
        context: {
            proxy: ''
        }
        schema: {
            description: "Perform a search using search engine. It can be used to find web pages, images, videos, or any other content based on provided keywords."
            parameters: {
                type: object,
                properties: {
                    query: {
                        type: string,
                        description: "The search terms or keywords"
                    },
                    num_results: {
                        type: number,
                        description: "The number of results to return"
                    },
                    language: {
                        type: string,
                        description: "The language of the search results"
                    },
                    search_type: {
                        type: string,
                        description: "The type of search",
                        enum: [
                            web,
                            image,
                            video
                        ]
                    }
                },
                required: [
                    query
                ]
            }
        }
        handler: {|x, ctx|
            if (which ddgr | is-empty) { error make {msg: "web_search needs ddgr (not installed); wiki_search searches Wiktionary and Wikipedia"} }
            let n = $x.num_results? | default 10
            let p = if ($ctx.proxy? | is-empty) {
                []
            } else {
                [--proxy $ctx.proxy]
            }
            ddgr --json query $x.query -n $n ...$p
        }
    }

    # Wiktionary and Wikipedia by the MediaWiki search API (no key): titles, snippets and page URLs, for web_fetch.
    ai-config-env-tools wiki_search {
        context: {}
        schema: {
            description: "Search Wikipedia (topics; the default) or Wiktionary (words: etymology, cognates, senses in many languages) and return matching pages with a snippet; read one with wiki_page."
            parameters: {
                type: object
                properties: {
                    query: {type: string, description: "The search terms"}
                    site: {type: string, enum: [wikipedia, wiktionary], description: "Which wiki (default wikipedia)"}
                    num_results: {type: number, description: "How many results (default 8)"}
                }
                required: [query]
            }
        }
        handler: {|x, ctx|
            let site = $x.site? | default wikipedia
            let host = $"https://en.($site).org"
            let n = $x.num_results? | default 8
            let q = $x.query | url encode
            http get -H {User-Agent: 'ai.nu wiki_search (nushell)'} $"($host)/w/api.php?action=query&list=search&format=json&srlimit=($n)&srsearch=($q)"
            | get query.search
            | each {|r| {title: $r.title, url: $"($host)/wiki/($r.title | str replace -a ' ' '_' | url encode)", snippet: ($r.snippet | str replace -ar '<[^>]+>' '')} }
        }
    }

    # A wiki page as its source text (wikitext: compact, and on Wiktionary the etymology and cognate templates).
    ai-config-env-tools wiki_page {
        context: {}
        schema: {
            description: "Read a Wikipedia or Wiktionary page by its title, as its source text (on Wiktionary: etymology, cognates and senses in every language section)."
            parameters: {
                type: object
                properties: {
                    title: {type: string, description: "The page title, as wiki_search gives it"}
                    site: {type: string, enum: [wikipedia, wiktionary], description: "Which wiki (default wikipedia)"}
                    max_chars: {type: number, description: "Cut the page to this many characters (default 12000)"}
                }
                required: [title]
            }
        }
        handler: {|x, ctx|
            let site = $x.site? | default wikipedia
            let t = $x.title | str replace -a ' ' '_' | url encode
            http get -r -H {User-Agent: 'ai.nu wiki_page (nushell)'} $"https://en.($site).org/w/index.php?title=($t)&action=raw"
            | str substring 0..($x.max_chars? | default 12000)
            | $"Source: https://en.($site).org/wiki/($t)\n\n($in)"
        }
    }

    # Scholarly works by OpenAlex (open, no key): title, year, venue, DOI, an open-access link and the abstract.
    ai-config-env-tools scholar_search {
        context: {}
        schema: {
            description: "Search scholarly papers and books (OpenAlex) and return title, year, venue, DOI, an open-access URL where there is one, and the abstract."
            parameters: {
                type: object
                properties: {
                    query: {type: string, description: "The search terms"}
                    num_results: {type: number, description: "How many results (default 6)"}
                }
                required: [query]
            }
        }
        handler: {|x, ctx|
            let n = $x.num_results? | default 6
            let q = $x.query | url encode
            http get -H {User-Agent: 'ai.nu scholar_search (nushell)'} $"https://api.openalex.org/works?search=($q)&per-page=($n)"
            | get results
            | each {|w|
                # OpenAlex gives the abstract as word → positions
                let inv = $w.abstract_inverted_index? | default {}
                let abstract = if ($inv | is-empty) { '' } else {
                    $inv | transpose word pos | each {|p| $p.pos | each {|i| {i: $i, w: $p.word} } } | flatten | sort-by i | get w | str join ' ' | str substring 0..1500
                }
                {source: ($w.doi? | default ($w.id? | default '')), title: $w.title?, year: $w.publication_year?, venue: ($w.primary_location?.source?.display_name? | default ''),
                 doi: ($w.doi? | default ''), open_access: ($w.open_access?.oa_url? | default ''), abstract: $abstract}
            }
        }
    }
}
